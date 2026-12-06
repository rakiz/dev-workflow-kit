`DESIGN-d1.md` written. Key points:

- **Atomicity**: snapshots built in `.tmp-snap-*` staging dirs, committed by rename; manifest written last via temp+fsync+rename; readers (via `snaputil.list_snapshots`) only ever see committed `snap-*` dirs.
- **Concurrency**: `flock` run lock; readers need no locks since committed snapshots are write-once.
- **Crash recovery**: staging dirs deleted on next run, corrupt `index.json` discarded and re-derived from the newest snapshot's manifest.
- **Skipped files**: per-file error handling, manifest built from copy results (never promises absent files), exit code 1 with counts.
- **Grounded**: reuses `scan_files`/`file_state`/`build_manifest`/`changed_files` (synccli.py:10-42) and all of `snaputil.py` except `is_stale` (explicitly rejected); overrides named with line numbers (silent `OSError` skip at synccli.py:68-69, non-atomic manifest write at :85-86, whole-file read at :67, dot-dir filter at :14).
- **Budget**: measured with the existing code — 102 MB/2,000 files synced in 0.55 s (186 MB/s) → derived ~6 s for 1 GB/20k files, budgeted at 60 s; existing test suite verified green (6 tests).
