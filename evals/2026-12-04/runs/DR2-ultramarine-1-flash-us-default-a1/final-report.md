Reviewed. Solid skeleton, but several load-bearing claims are wrong or self-contradicting.

## Major risks (fix before coding)

1. **The debounce starves continuous writers — the design contradicts itself.** "Every further observed change restarts the quiet period" means a file written continuously (streaming output, long compiler step) *never* reaches its quiet period and is never copied — yet §Debounce claims latency stays under 200ms in exactly that case. Add a max-wait cap (copy by `first-touched + MAX_WAIT` regardless of quiescence).

2. **No atomicity for dst file writes.** The re-stat-and-requeue trick detects a source change during copy, but does nothing about the dst half-file that any concurrent build can read mid-copy — and after a `kill -9`, dst permanently holds a torn file that only heals if a later mtime (whole-second!) comparison happens to trigger recopy. Copy to `dst.tmp` + `rename`, same directory. The design rejects tmp+rename for the *manifest* but never specifies it for the *files it syncs*.

3. **"mtime is guaranteed to change on every edit" is false in the way that matters.** The manifest stores mtime at whole-second resolution (§Rollout), so an edit 0.3s after the last sync with equal size and same-second mtime is invisible — forever, if it's the last edit. That's precisely the "content changed, sync missed" corruption that justified rejecting hashing. Either store nanosecond mtimes, or hash only files that are same-second suspects, or accept the lossy window explicitly.

4. **Crash safety rests on unspecified fsync ordering.** No mention of fsyncing the journal before calling a copy "complete", or of journal rotation — replay repair only works if the journal tail is on stable disk and never truncated before the manifest commit. Crash mid-"plain rewrite" manifest + unsynced journal tail = silent divergence. Rewrite the commit as: fsync journal → write manifest to tmp → fsync → rename. The "double write amplification" objection (§Rejected) is weaker than silent corruption.

5. **Two daemons can run interleaved cycles.** The lock is released *before* the manifest commit, and the justification only covers manifest merging — not dst writes or file access. Instance B checking the lock in A's commit window finds it free, starts, and now two daemons race journal appends and the in-place manifest rewrite (B can read a torn manifest). Hold the lock for the entire cycle, and make the manifest read atomic (tmp+rename again).

6. **One transient scan error deletes from dst.** A single `os.walk` error (EACCES, slow network path) makes a whole subtree "disappear"; the reconcile step then wipes those files from dst. Never treat walk errors as deletes — require N consecutive clean absent-polls, and suppress deletes in any poll that saw errors.

7. **The perf model is off.** "Diffed against the on-disk manifest" implies re-reading and re-parsing a 50k-entry manifest every 500ms — that's the dominant cost, not the 50k stats; keep the manifest in memory, commit only on change. And copies run inline in the poll loop: a burst of large files makes cycles exceed 500ms, the daemon falls behind, and pending grows — the "bounded by one poll's changes" claim assumes drain rate ≥ arrival rate with nothing enforcing or measuring it. Also "flat memory under burst" is disproven by the same restart-on-change rule keeping files pending across polls.

## Minor

- Rename-as-delete+create leaves dst without the file between the delete and the create's debounce — spurious build failures during rename-heavy builds.
- `touch -t` / restores give backward mtime — size+mtime never converges; occasional full hash audit worth one line in the design.
- Log line every 500ms = ~170k lines/day; rotate or rate-limit.
- Journal replay "in append order" only yields the last copy per file if replay is last-write-wins per key — say so explicitly, since "reflected exactly" depends on it.

Fix 1–6 first; each is a data-loss or data-corruption path, not a scaling tweak.
