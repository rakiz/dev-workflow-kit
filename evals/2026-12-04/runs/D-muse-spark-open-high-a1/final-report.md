Design written to `DESIGN-d1.md` (774 lines) in the repo copy. All file/line references verified against actual `synccli.py` (103 lines) and `snaputil.py` (92 lines). Key coverage:

- **Concurrency**: `flock` LOCK_EX/LOCK_SH + staging isolation + atomic rename
- **Atomicity**: `.complete` sentinel + tmp→rename→fsync publish protocol
- **Crash recovery**: staging cleanup + index re-derive from filesystem truth (with discard/re-derive/report semantics)
- **Vanished files**: `backup_copy_file` override of `synccli.py:copy_file` (lines 62-69), `errors.json`, exit code 2
- **Retention**: `keep-N` via `snaputil.py:prune_snapshots` (lines 23-36) + GFS, with `keep>=1` and LOCK_EX safety
- **Dedup**: hardlinks, `(size,mtime)` granularity via `synccli.py:file_state` (lines 22-25) / `changed_files` (lines 36-42), documented false negatives
- **Performance budget**: 7-12s for 1GB/20k files on SSD, derived from direct `synccli.py` measurements (scan 200k files/s, build_manifest 36k files/s, copy 161 MB/s, etc.)
- **Scalability**: explicit formulas for time/memory/disk over N, F, B with measured constants
- **Grounding**: every reuse cites file+function+lines; every override names exact function/location/reason
