# Critique — `syncd` v2 design

## Wrong assumptions

1. **`mtime` guarantee (line 58):** "mtime is guaranteed to change on every edit" is false. Editors and tooling routinely preserve or reset mtime: atomic-write saves (vim/IntelliJ `O_TRUNC`), `cp -p`, `rsync --times`, `install`, build outputs created from a stale template. With the synccli whole-second resolution already in play (line 73), two writes inside the same second are invisible. **This is the #1 correctness bug in the design**, independent of load.

2. **"Pending set is bounded by one poll's worth of changes" (lines 21–24):** Math is wrong. 500 ms polls over a build burst can accumulate several cycles before each file's 200 ms debounce elapses, and slow copies stretch the bound further. There is no cap; only a claim.

3. **Lock released before manifest commit (lines 44–48):** Contradicts "exactly one daemon ever writes into `dst`" (line 43) and "entries that merge cleanly" is not substantiated. Two writers interleaving manifest rewrites + journal appends can produce a partially overwritten manifest and a journal whose ordering diverges from on-disk state. The guard needs to span the full cycle or the design must accept a single-writer contract end-to-end.

4. **"Plain rewrite is acceptable because journal repairs it" (lines 32–34):** Journal only records *completed* copies. A torn manifest on a non-crash exit (kill -9 mid-rewrite) loses *all entries not yet journalled this cycle*; replay cannot reconstruct them. The repair claim is half-true.

5. **Integrity without atomic dst writes (lines 26–28):** Re-statting the source after copy detects a race but does not prevent a truncated `dst` from a SIGKILL or power loss mid-copy. No tmp+rename for copies themselves.

6. **Polling 500 ms is portable and bounded (lines 12–15, 55–57):** True only on a healthy local FS. Network mounts, antivirus, Spotlight indexing, encrypted volumes, or first-time cold cache routinely push a 50 k-file `os.walk` well past 500 ms. Once scan time exceeds the interval, the daemon runs continuously behind with no backpressure signal.

## Will break under real load

| Load | Symptom |
|---|---|
| Sub-second re-saves (e.g. autosave, `npm run watch`) | Silent drops — see #1 |
| Build burst of 200+ files in 2 s | Pending dict grows, disk thrashes, interactive UI stalls; no bound or throttling |
| Slow `/dst` (network FS, encrypted APFS) | Each cycle overruns; daemon permanently behind; no warning surfaced to user |
| Long-running daemon (weeks) | Journal grows unbounded — no rotation/compaction policy |
| File deleted then immediately recreated within one poll | Flapped as delete+create; lifetime metadata lost; race mentioned, not solved |
| 50 k files with deep nesting, symlinks, ACLs | None addressed: symlink policy, dir creation ordering, permission errors, hidden files — all gaps |
| Power loss mid-cycle | Torn manifest + truncated dst copy; repair path only covers completed copies |
| Heavy files (logs, artifacts >100 MB) | One poll cycle copies them inline with no bandwidth governor or prioritization |

## Change first (before writing any code)

1. **Drop the mtime guarantee.** Either hash content on candidate files (sha1 is fine for sync, not for security), or pair mtime with `ctime` + size + `st_ctime_ns` + a "modified within last poll" floor. Don't rely on whole-second mtime alone — synccli's format can be migrated, the cost of silent drops is higher than the migration.
2. **Bound and instrument the backlog.** High-water mark on the pending dict (drop oldest or stall the poller); per-cycle histogram of scan time and copy durations; warn when scan time > 70% of poll interval.
3. **Make dst writes and manifest commits atomic.** tmpfile in same dir → fsync → rename → fsync dir. The "extra fsync" objection (line 60) is wrong: one fsync per cycle on a manifest that already gets rewritten is noise; safety is the whole point of the journal.
4. **Hold the single-instance lock across the entire cycle** including journal commit, or remove the "second instance merges cleanly" claim and document hard single-writer semantics. Pick one — current spec has both.
5. **Add a delete grace window** (e.g. file missing for two consecutive scans) before removing from `dst`/manifest. Closes the recreate-after-delete race.
6. **Add an explicit policy section** for: symlinks, hidden files, permissions/ACLs, file-size cap, slow-FS backoff, large-file throttling, journal rotation. Today every one of these is an implicit default.

Items 1, 3, 4 are correctness bugs in the design itself. 2 and 6 are missing backpressure; the daemon will run away on any real workstation before load testing even starts.
