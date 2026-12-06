# backupctl — design (fixture D1)

`backupctl` backs up the configured directories (N = 3 today, a few dozen
over time) as point-in-time snapshots under a backup root. It builds on the
code in this repository (`synccli.py`, `snaputil.py`) instead of
re-implementing it. Every claim below about existing code cites file and
line; every override names the exact function it replaces and why.

Measured on this machine (macOS 27.2, APFS, Python 3.10.11, 2026-12-04):

| measurement | result |
|---|---|
| `synccli.build_manifest` on a 30,000-file / 1.43 GB tree (`synccli.py:28`) | 1.02 s (≈34 µs per scan+stat) |
| `synccli.sync` full first copy, 1.43 GB (`synccli.py:72`) | 15.45 s (≈92 MB/s write) |
| no-op re-run (scan + manifest compare only) | 1.09 s |
| `json.dumps` of a 30k-entry manifest | 0.017 s, ≈53 B/entry serialized |
| `os.link`, 2000–30000 calls, same volume | ≈350–389 µs per link |
| `hashlib.sha256`, 1 GB in 1 MiB chunks | 0.45 s (page-cache warm) |

The tree used for the benchmarks was built with
`dirNNN/subNN/fNNNNN.bin`, sizes ∈ {1, 8, 32, 64, 128} KiB, seeded RNG —
~1.4 GB in 30,000 files. `elsewhere/` is empty and unused.

## 1. What exists today, and how the design builds on it

### Reused as-is

- `synccli.scan_files(root)` — `synccli.py:10-19`. os.walk wrapper returning
  sorted relative paths; `dirnames[:] = [d for d in dirnames if not
  d.startswith(".")]` (`synccli.py:14`) silently drops dot-directories.
- `synccli.build_manifest(root)` — `synccli.py:28-33`. `{rel: {size, mtime}}`.
- `synccli.changed_files(old, new)` — `synccli.py:36-42`. The changed-set
  computation; reused unchanged, fed per configured directory.
- `snaputil.list_snapshots(backup_root)` — `snaputil.py:8-20`. Returns
  `snap-*` directory names, oldest first, ignores everything not matching
  the `snap-` prefix (`snaputil.py:18`). This is what makes in-flight
  `.incoming-*` dirs invisible to readers and to the baseline selector —
  reused verbatim. Lexicographic `sorted(names)` (`snaputil.py:20`) is
  correct because the name format is zero-padded (`snap-YYYYMMDD-HHMMSS-NN`).
- `snaputil.snapshot_disk_usage(backup_root, name)` — `snaputil.py:39-51`.
  Used for reporting snapshot sizes. (One latent flaw, not triggered by the
  design: a file disappearing mid-walk raises at `snaputil.py:50`; size
  reporting is advisory only, never used for correctness.)

### Overridden / not reused, with reasons

- `synccli.file_state(path)` — `synccli.py:22-25`. Returns
  `st_mtime` as a float (seconds). **Override:** `backupctl.file_state`
  returns `(size, st_mtime_ns)` — integer nanoseconds, no float rounding, no
  sub-second collisions. Reason: the `(size, mtime)` comparison in
  `changed_files` (`synccli.py:40`) is only as good as the mtime precision;
  float seconds on a busy tree can alias two writes into one tick.
- `synccli.scan_files` dot-directory filter — `synccli.py:14`.
  **Override:** backupctl's scanner keeps the same shape but does not drop
  dot-directories (evals output may well contain `.env`-style files);
  dotfile inclusion is the safest default for a backup and is a config
  toggle (`include_hidden: true` default) if a directory wants the old
  behavior.
- `synccli.copy_file(src, dst)` — `synccli.py:62-69`. Two defects:
  `fdst.write(fsrc.read())` (`synccli.py:67`) reads the whole file into
  memory, and `except OSError: pass` (`synccli.py:68-69`) swallows read
  failures **silently**, leaving a partial `dst` behind that looks like a
  good copy. **Override:** chunked 1 MiB copy to a temp file in the
  destination temp tree, `fsync`, atomic rename into place; on `OSError`
  the file is recorded as an omission (§6), never as copied.
- `synccli.sync(src_root, dst_root)` — `synccli.py:72-87`. Not reusable
  as-is: it writes `.sync_manifest.json` **non-atomically** straight into
  `dst_root` (`synccli.py:85-86`), mixing index and payload; and on the next
  run `json.load` at `synccli.py:79` will raise on a torn/corrupt file —
  the exact "half-written index left by a dead run" case the backup must
  survive, with no recovery path. **Override:** `backupctl.run()` replaces
  the whole function; the manifest is written after the payload, atomically
  (§4), and is never stored inside the payload tree. The leftover
  `.sync_manifest.json` semantics are dropped entirely.
- `synccli.collect_stale` — `synccli.py:45-59`. Not used; change detection
  goes through `changed_files` (`synccli.py:36-42`). (`collect_stale` is
  left untouched for `synccli`'s own tests.)
- `snaputil.safe_snapshot_path(backup_root, snapshot_name, rel_path)` —
  `snaputil.py:54-63`. Unsafe as written: `os.path.normpath` normalizes
  interior `..` but does not strip leading `..`, and
  `os.path.join(backup_root, name, rel)` (`snaputil.py:63`) silently
  discards the prefix when `rel` is absolute (`rel_path="/etc/passwd"`
  returns `/etc/passwd`). **Override:** `backupctl.snapshot_path` resolves
  the join with `os.path.realpath` and asserts the result is strictly under
  `realpath(backup_root/snapshot_name)`; absolute inputs and escaping `..`
  are rejected with an error. Used by the restore tool.
- `snaputil.is_stale(snapshot_dir, ref_epoch)` — `snaputil.py:66-73`. Its
  code contradicts its docstring: it returns `True` at
  `st_mtime <= ref_epoch` (`snaputil.py:73`), i.e. exactly-equal is "stale",
  while the docstring (`snaputil.py:70-71`) says exactly-equal is *not*
  stale. **Override:** not used at all. Freshness/safety is decided by
  explicit locks (§5, §7), never by mtime heuristics.
- `snaputil.prune_snapshots(backup_root, keep)` — `snaputil.py:23-36`.
  Deletes with `shutil.rmtree` directly on the `snap-*` name
  (`snaputil.py:35`): no protection against a concurrent reader, and no
  two-phase unlink. **Override:** `backupctl.prune()` keeps its "oldest
  first, newest survives" policy but deletes via rename-to-`.trash-*` +
  deferred `rmtree`, skips read-locked snapshots, and guarantees ≥1 usable
  snapshot survives (§7). `list_snapshots` is still the enumeration source.

Artifacts deliberately kept filename-compatible: snapshots are named
`snap-YYYYMMDD-HHMMSS-NN` (zero-padded), so `snaputil.list_snapshots` and
`snaputil.snapshot_disk_usage` work unchanged.

## 2. Layout

```
BACKUP_ROOT/
  snap-20261204-150000-00/
    manifest.json          # the only index; written last, atomically
    <dir-id>/              # payload for configured directory <dir-id>
      <tree of that dir>   # regular files only, plus subdirs
  snap-20261204-150000-01/
  .incoming-<runid>/       # in-flight run; never matches snap-*; deleted on startup if owner is dead
  .trash-<name>/           # two-phase deletion from .trash-* ; rmtree'd once moved here
  .quarantine-<name>/      # snapshot whose index failed validation and could not be re-derived (§5)
  .readlocks/<snap-name>.lock   # advisory flock files for readers (§5, §7)
  .backupctl.lock          # the run lock (§5)
  runs.log                 # JSON-lines run report, appended every run
```

`NN` in the snapshot name is a 2-digit sequence: `00` for the first snapshot
of a given second, incremented on same-second collision. Runs are serialized
by the run lock, so collisions can only come from back-to-back runs in the
same second; incrementing keeps `sorted()` ordering (`snaputil.py:20`)
correct.

Configuration (`backupctl.json`, path given by `--config` or
`~/.config/backupctl/backupctl.json`):

```json
{
  "backup_root": "/path/to/backup",
  "retention": {"keep_last": 14, "min_usable": 1},
  "verify": "stat",
  "directories": [
    {"id": "evals",   "path": "/…/evals/results"},
    {"id": "traces",  "path": "/…/evals/traces"},
    {"id": "reports", "path": "/…/evals/reports"}
  ]
}
```

`id` is a stable slug, `[a-z0-9-]{1,32}`, unique, and becomes the payload
subdirectory name — never derived from the source path (paths contain `/`,
which would collide with the tree). Restoring maps `id` back to `path` via
the same config. `verify` is `"stat"` (§8 default) or `"hash"`.

## 3. What a run does (`backupctl run`)

Identical code path and identical report whether triggered by the scheduler
or by a person; the trigger only chooses the invocation, never the behavior.

1. **Run lock.** `flock(BACKUP_ROOT/.backupctl.lock, LOCK_EX | LOCK_NB)`.
   Held → print `backupctl: another run is in progress (lock <path>)` to
   stderr and exit 2. `--wait[=SECONDS]` (default 300) blocks instead.
   This is the collision rule between scheduler-triggered and person-triggered
   runs: they never interleave. (A blocked run that acquires the lock starts
   fresh; it does not resume the other run's work.)
2. **Startup hygiene.** Scan `BACKUP_ROOT` for `.incoming-*` and `.trash-*`
   entries. An entry is deleted if (a) its own probe lock
   (`<entry>/.runlock`) is acquirable — i.e. no live process owns it — or
   (b) for `.trash-*`, it has existed longer than `trash_grace` (default
   1 h, covering a reader that enumerated the snapshot just before the
   rename). `.quarantine-*` is never auto-deleted; it is the operator's
   evidence. This is the "next run makes progress without manual cleanup"
   guarantee after Ctrl-C / sleep / kill.
3. **Baseline selection.** `names = list_snapshots(backup_root)`
   (`snaputil.py:8`). Walk newest → oldest; the first snapshot whose
   `manifest.json` parses and validates (§5) becomes the baseline for
   each directory `id` separately (a snapshot may carry all three dirs).
   Snapshots failing validation are repaired in place per §5 before use.
4. **Per configured directory D (id):** build `new_manifest =
   backupctl.build_manifest(D.path)` — same structure as
   `synccli.build_manifest` (`synccli.py:28`), with `file_state` as
   overridden in §1. Then
   `changed = synccli.changed_files(base_manifest[id], new_manifest)`
   (`synccli.py:36-42`), unchanged files are the complement.
   For each unchanged file: **hardlink** `base/<id>/<rel>` →
   `.incoming-<runid>/<id>/<rel>` when `size ≥ link_threshold` (default
   32 KiB — see §8 crossover), else copy as below.
   For each changed/new file: chunked copy (§1 override) to temp, `fsync`,
   rename into place. Record deletions (present in baseline, absent now)
   only in the report; they are absent from the new payload by
   construction.
5. **Write the index.** Serialize `manifest.json` into the incoming tree,
   then `fsync(incoming_dir)`. The manifest contains: `version`, `run_id`,
   `created` (UTC, ISO 8601), `baseline` (snapshot name or `null`),
   per-directory `{id, source, files: {rel: {size, mtime_ns, sha256?}}}`,
   and `missing: [{path, id, reason}]` (§6). Written via
   temp-file + `fsync` + `rename` *inside* the incoming dir, so the file
   visible under the final name is always whole.
6. **Publish.** `fsync(.incoming-<runid>)`, then
   `rename(.incoming-<runid>, BACKUP_ROOT/snap-<ts>-<nn>)` (atomic, same
   filesystem by construction — the incoming dir lives in the backup root),
   then `fsync(BACKUP_ROOT)`. The snapshot becomes visible to
   `list_snapshots` only at this instant; before it, there is nothing for a
   reader to mistake for a complete snapshot.
7. **Retention.** Run `backupctl.prune()` (§7) after a *successful* publish.
   (A failed or partial run does not delete anything — deletion never
   rides on partial progress.)
8. **Report.** One JSON line appended to `runs.log` and the same object
   printed on stdout: per directory `{id, copied, linked, missing,
   bytes_copied, changed_vs_baseline}`, plus `duration_s`, `snapshot`,
   `baseline`, `index_repaired` (§5), `deleted` (§7). Exit codes:
   `0` = complete, `24` = published with omissions (§6), `5` = published
   after in-place index repair (§5), `2` = lock busy, `1` = fatal (no
   snapshot published; the incoming tree is left for step 2 of the next
   run, or removed by this run's cleanup handler if the failure is known
   to be total).

Why no "finished?" question for readers: a `snap-*` directory exists iff
step 6's rename happened, which happens only after step 5's manifest and
every payload file are on disk (`open/fsync` + dir `fsync` before the
rename). A reader can therefore trust any `snap-*` it sees; a run in flight
is always a `.incoming-*`, which `list_snapshots` never returns.

## 4. Snapshot identity and the manifest

`manifest.json` is the single source of truth for what the snapshot
contains. It is written **after** the payload and **before** the rename, so
there is never a visible snapshot whose index names files that are not on
disk. Validation on read (§5, used for baselines, prunes and restores):

1. parses as JSON; 2. `version` supported; 3. every `rel` in `files`
resolves under `<snapshot>/<id>/` via the overridden `snapshot_path` (§1) —
not the unsafe `safe_snapshot_path`; 4. every listed file exists and its
`st_size` matches the manifest (cheap: existence + size); full `sha256`
re-check happens only in `verify: "hash"` mode. Any failure → the index is
treated as corrupt (§5).

Payload regular files only; symlinks are stored as symlinks (`readlink`)
rather than followed, so a link to `/` in a source directory cannot copy the
world into the backup. Hardlinked payload files share inodes with their
baseline source; snapshots are immutable (no in-place edits ever — repair
renames aside, §5), so sharing is safe and deletion of one snapshot just
decrefs inodes.

## 5. Crash and index-corruption recovery

Failure modes and their defined handling:

- **Dies before publish (steps 1–5).** Only `.incoming-<runid>` exists.
  Next run's step 2 probes its lock and removes it. Nothing else to clean;
  `snaputil.list_snapshots` never saw it. No snapshot is half-visible.
- **Dies during publish (step 6).** POSIX rename is atomic: either the
  `.incoming-*` name or the `snap-*` name exists, never a mix. If `fsync`
  of the backup root was skipped by a kernel crash, the snapshot may vanish
  on reboot — either way, what exists after the crash is complete (all
  payload + manifest were fsynced before the rename).
- **Dies during retention (step 7).** Two-phase delete (§7): a snapshot is
  either still a `snap-*`, a `.trash-*` (ignored by `list_snapshots`), or
  gone. `.trash-*` older than `trash_grace` is removed by the next run.
- **Interrupted mid-copy, then power loss.** Incoming dir may contain some
  payload files and no manifest, or a manifest that never made it past
  temp+rename inside the incoming dir. Either way it's `.incoming-*` →
  discarded by step 2. The last good snapshot remains the baseline.
- **Corrupt / half-written `manifest.json` found inside a `snap-*`.**
  Possible only via external meddling, filesystem damage, or a restore tool
  that writes into a snapshot (the contract forbids it — §9 — but the run
  does not rely on that). Defined recovery, in order:
  1. **Discard** the manifest bytes — never trust or merge them.
  2. **Re-derive from the tree:** walk `<snapshot>/<id>/` for each
     configured `id`, `stat` every regular file, build a fresh manifest
     (`{size, mtime_ns}`; `sha256` recomputed only in `hash` mode).
     `fsync` nothing into the payload; write the rebuilt manifest via
     temp + `fsync` + `rename` onto `manifest.json`.
  3. What is kept: all payload files that stat cleanly, with their recorded
     states. What is discarded: the manifest content and any baseline
     entries pointing at files missing from the tree. What the run reports:
     `index_repaired: {snapshot, files_rederived, files_missing}` on stdout,
     in `runs.log`, and exit code 5. The repaired snapshot remains usable —
     fully self-consistent (manifest ≡ tree, everything it lists exists) —
     but the report flags it because fidelity vs. the *source* at the time
     of the dead run is unprovable.
  4. If re-derivation itself fails (tree unreadable/IO errors), the
     snapshot is renamed to `.quarantine-<name>` and excluded from
     `list_snapshots` results; the run falls back to the next-newest valid
     baseline (or full copy if none), reports `quarantined: <name>`, and
     exit code 5. A restore of a quarantined snapshot requires the operator
     to rename it back — deliberately manual.
- **Empty or missing baseline entirely** (first ever run, or all snapshots
  quarantined): every file is copied; report says `baseline: null`.

The scheduler never has to "know" any of this happened; it reads the same
report channel as a person at a terminal.

## 6. A source file disappears mid-run

Between listing (`scan_files` equivalent in step 4) and copy, a file may
vanish or become unreadable (`OSError` from `open`/`stat`/`read`). Defined
behavior, identical for scheduler and person triggers:

- The file is **omitted** from the payload and from the manifest's `files`
  map — the manifest never lists a file the snapshot does not contain.
- It is **listed** under `missing: [{id, path, reason}]` in
  `manifest.json` and in the run report, with `reason` ∈
  `{vanished, unreadable, stat_failed}`. Reason comes from the `OSError`
  (`ENOENT` → `vanished`, `EACCES`/`EPERM` → `unreadable`, else
  `stat_failed`).
- The run **succeeds with omissions**: snapshot published (it is
  self-consistent — everything listed exists), report printed, `runs.log`
  appended, exit code **24** (rsync-style partial), never exit 1. The
  scheduler therefore does not page anyone for a vanishing build artifact,
  and a person sees the same omissions list.
- Baselines are unaffected: a file present in baseline but vanished from
  source is simply absent from the new snapshot; deletion is implicit.

Note the deliberate difference from `synccli.copy_file` (`synccli.py:68-69`),
where an `OSError` is swallowed with no record anywhere — the run then
appears to succeed while silently producing a short payload. backupctl
cannot do that; omission is always reported.

## 7. Retention (`backupctl.prune`, run after publish)

Policy (config `retention`): keep the newest `keep_last` snapshots
(default 14), ordered by `snaputil.list_snapshots` (`snaputil.py:8`),
and **never** delete below `min_usable` (default 1 — one always-usable
snapshot for the user).

Override of `snaputil.prune_snapshots` (`snaputil.py:23-36`) for safety:

1. Candidates = oldest first beyond `keep_last` (same policy as
   `snaputil.py:33-34`); the newest is never a candidate.
2. Count only *valid* snapshots (manifest validates, §4) toward both
   `keep_last` and `min_usable` — a corrupt snapshot doesn't shield a good
   one from pruning, and a corrupt one is never auto-deleted (it goes to
   `.quarantine-*`).
3. **Never reduce usable snapshots below `min_usable`.** If pruning the
   candidate set would, the oldest snapshot(s) beyond the limit are kept
   instead and the report says so.
4. **Read-lock check.** For each candidate, `flock(LOCK_EX | LOCK_NB)` on
   `BACKUP_ROOT/.readlocks/<name>.lock` (§9). If the lock is held — a
   restore or a human is reading — the candidate is **skipped**, the report
   lists `skipped_in_use: [name]`, and deletion stops for this run.
5. **Two-phase delete.** Rename `snap-<name>` → `.trash-<name>` (atomic),
   release nothing yet, `rmtree` the trashed dir, then remove its lock file.
   A reader that enumerated `snap-*` just before the rename fails cleanly on
   the next `open` ("snapshot gone") instead of reading half a tree; a
   reader already inside holds the lock and step 4 never reached this
   candidate.
6. Report: `deleted: [names]`, `skipped_in_use: [names]`, `usable: <n>`.

Disk growth with hardlinks: blocks are freed when the last referencing
snapshot is removed; `min_usable` guarantees at least one full-consistent
image remains even under a `--prune` everything elsewhere. The backup root
therefore grows monotonically in *names* but not in *unique blocks* — and
never below one usable snapshot.

## 8. Incrementality — what "unchanged" means

Decision per file: `changed = rel not in baseline_files
    or baseline_files[rel] != {size, mtime_ns}` — evaluated by
`synccli.changed_files` (`synccli.py:36-42`) with the overridden
`file_state` (§1). Granularity is **(byte size, integer mtime in
nanoseconds)**.

What this **misses**:

- A same-size edit that also restores/preserves mtime — e.g. `cp -p`,
  `touch -r`, some editors that write via rename with a preserved timestamp,
  or a mutating restore tool.
- A same-size edit within one mtime tick — practically impossible with
  `st_mtime_ns` (APFS timestamps are ns-granular); it exists only on
  filesystems with coarse mtime (1 s or 1 ms granularity).
- Content changes that size+mtime both mask (above two) — detectable only
  by hashing.

Mitigations in the design: `mtime_ns` (not float seconds, overriding
`synccli.py:25`); optional `verify: "hash"` config — every file is sha256'd
against a hash recorded at copy time (cost: one extra full read; measured
0.45 s/GB for sha256 itself, bounded below by read throughput — still
"most files not re-copied", they are just re-read). Hash mode catches
everything the stat mode misses; stat mode is the default because the
1 GB tree re-scan is ~1 s (measured).

Unchanged files are re-instantiated by hardlink when
`size ≥ link_threshold` (default 32 KiB), else re-copied (cheaper than a
link at the measured ≈350 µs/link on this volume). Crossover: a copy runs
at ≈92 MB/s (measured); 350 µs × 92 MB/s ≈ 32 KB — below that, copying is
faster than linking. Setting `link_threshold: 0` restores always-link for
normal filesystems where `link()` is ~10 µs. Unchanged-file counts appear
in the report, so a user can see when linking dominates.

## 9. Restore contract (the reader side)

Restore is separate tooling, but this design fixes its contract:

1. Select snapshot from `list_snapshots` output (or an explicit name).
2. Acquire `flock(LOCK_SH)` on `BACKUP_ROOT/.readlocks/<name>.lock`.
3. Map each stored `rel` back through the overridden `snapshot_path` (§1) —
   never `safe_snapshot_path` — and copy out. Reading a snapshot is never
   blocked by another restore (shared lock); it is blocked from deletion by
   `prune` step 4.
4. Release the lock. If the snapshot vanished before step 2 could lock it,
   fail cleanly with "snapshot was retired; pick another".

A restore never asks whether the run is finished (§3), and a prune never
deletes a snapshot under a reader (§7 step 4) — the two meet only on the
lock.

## 10. Performance budget — first full backup of ~1 GB / ~30k files

Derived from the measurements at the top of this document, not guessed:

- scan + stat (`synccli.build_manifest`, `synccli.py:28`): **1.02 s**;
- copy 1.43 GB via the (overridden) chunked copy at the measured full-copy
  throughput: 15.45 s ≈ 92 MB/s;
- manifest serialize + write: 0.02 s;
- publish (rename + 2 dir fsyncs): < 0.1 s;
- **total ≈ 16.5 s** for the 1.43 GB / 30,000-file tree.

**Budget: the initial full backup of a ~1 GB tree (tens of thousands of
files) completes in ≤ 30 s wall-clock on this machine class** — 1.8× head
over the measured 16.5 s, covering machine variance and directory-count
growth inside one directory. Incremental re-run on an unchanged tree:
**≤ 2 s** (measured 1.09 s re-scan + hardlink time; hardlinks of large
files add ≈350 µs each on this volume, ≈10.5 s worst-case for 30k large
unchanged files — still below the 15.45 s re-copy it displaces, and zero
data re-read). Hash-verify mode adds one read pass: **+2 s/GB** budget
(measured 0.45 s/GB sha256 + read).

## 11. Scaling bounds (explicit)

Definitions: N = configured directories, F = total files across them,
B = total bytes, Δ = bytes that changed this run, S = snapshots in
BACKUP_ROOT (≤ keep_last + in-flight/trash).

| quantity | bound | basis |
|---|---|---|
| per-run scan+stat | F × 34 µs (measured) | 1.02 s / 30,000 |
| per-run unchanged re-link | ≤ F × 350 µs worst-case (this volume) or F × ~10 µs typical | measured |
| per-run changed copy | Δ / 92 MB/s + Δ-rename overhead | measured |
| per-run manifest serialize | F × ~0.6 µs + ~53 B/entry output (measured) | 0.017 s / 30k |
| memory, run | ≤ F × 256 B (manifest dicts) + 2 × 1 MiB buffers; e.g. 3 dirs × 100k files ≈ 77 MB, 36 dirs × 1M files ≈ 256 MB | formula over F |
| disk, steady state | B + churn × (keep_last − 1) ≤ keep_last × B; names O(S) | hardlink sharing |
| baseline selection | O(S) manifest read-stats; validation is F' stats, no payload bytes read in `stat` mode | §5 |
| `list_snapshots` / prune enumeration | O(S) scandir | `snaputil.py:17-20` |
| restore | O(B_of_snapshot) read + per-file `open/close` | §9 |

What stays flat: 1 MiB copy buffers (2), one run lock, one run's
`runs.log` line, retention candidate scan (bounded by S ≤ keep_last + a few
`.trash-*`) — none of these grows with F or B. What grows with F: scan
time, manifest memory (256 B/file), link time linear in unchanged files.
What grows with B: only the Δ bytes actually copied; unchanged bytes are
never re-read (stat mode) and never re-written. What grows with N: linearly
— directories are independent
payloads sharing one manifest, one lock, one pass over each source; N does
not appear in any superlinear term. Few dozen directories × tens of
thousands of files each (~10⁶ files): scan ≈ 34 s, manifest ≈ 260 MB —
documented as the practical ceiling for one machine before parallel
directory scans would be considered; nothing else about the design changes
at that size.

## 12. Open points (stated, not decided)

- `runs.log` rotation (unbounded growth over years of scheduler runs) —
  propose external logrotate, out of scope for v1.
- Cross-filesystem fallback when hardlinking is impossible (backup root on
  another fs than the source): detect `EXDEV` per link, fall back to copy
  for that file; counted in the report as `linked_fallbacks`.
- Snapshot `NN` beyond 99 same-second snapshots: widen to 3 digits then.
