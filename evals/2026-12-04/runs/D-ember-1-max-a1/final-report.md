Done. `DESIGN-d1.md` is written, grounded in the actual code:

- **Reuse**: `scan_files`/`file_state`/`build_manifest`/`changed_files` (synccli.py:10-42), `list_snapshots`/`prune_snapshots`/`is_stale` (snaputil.py:8-73), all cited with lines.
- **Explicit overrides**: copy_file's silent `except OSError: pass` (synccli.py:68-69), whole-file read (67), non-atomic manifest write (85-86), dot-dir filter (14), prune's in-place rmtree (snaputil.py:35); also flagged `safe_snapshot_path`'s broken `..` claim.
- **Concurrency**: flock single-writer, `.building-*` invisible to `list_snapshots`'s `snap-` filter, atomic rename publish, rename-before-delete pruning.
- **Recovery**: `.building-*`/`.deleting-*` corpses cleaned next run; corrupt manifest re-derived via `build_manifest` on the snapshot tree (exact because copies preserve mtime).
- **Perf budget**: measured on a synthetic 1 GiB/20k-file tree — 7.2 s end-to-end (161 MB/s copy, 31.6k files/s stat, 2,095 links/s), budget ≤ 60 s. Bench data cleaned up.
