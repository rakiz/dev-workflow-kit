Done. `DESIGN-d1.md` (375 lines) is at the top of the repo copy. Worked alone, no subagents. Summary of what the design covers:

**Core architecture**
- **Layout**: `backup_root/<dir-id>/` with published `snap-YYYYMMDD-HHMMSS-<seq>` snapshots (the exact naming `snaputil.list_snapshots` already parses), a `.staging/` area for in-progress runs, `.trash/` for deletions, a per-directory `index.json`, and an flock-based `.lock`.
- **Atomicity**: snapshots are built in `.staging/`, the manifest written and fsynced last, then published by `os.rename` — readers only ever see complete snapshots. The index is written via temp+fsync+rename and is a cache; each snapshot carries its own manifest as its source of truth.
- **Crash recovery**: on lock acquisition, sweep `.staging/`, validate or re-derive the index from on-tree manifests (discard staging dirs and manifest-less snapshots, adopt published-but-unindexed ones), sweep `.trash/` — all reported by name and count.
- **Concurrency**: per-directory flock serializes runs; snapshots are immutable after publish; prune uses rename-to-`.trash` then delete so concurrent readers are safe under POSIX unlink semantics.
- **Vanishing sources**: explicit override of `synccli.copy_file`'s silent `OSError` swallow — per-file `copied/missing/unreadable` status in the manifest, exit code 2 on partial, identical for scheduler and human runs.
- **Incremental**: per-file `(size, mtime)` granularity via `synccli.file_state`/`changed_files` (with the blind spots stated), unchanged files hard-linked from the previous snapshot instead of copied.

**Grounding** — §10 is a table of 9 reused functions with file:line citations, 3 named overrides with reasons, and 2 explicitly-unused helpers.

**Measured, not guessed** — I ran the existing suite (6/6 pass) and benchmarked `synccli` itself: 2,176 files/s (~0.45 ms/file) on small files, 311 MB/s bulk throughput, 32.5k files/s no-op scan, 0.042 s manifest write, 0.2 ms rename. The 1 GB initial-backup budget derives from those constants: ~17 s typical, <120 s worst-case tiny-file profile; stated budget is <60 s with margin. Scaling claims are all explicit bounds in F/B/C/D/N/K in §8.
