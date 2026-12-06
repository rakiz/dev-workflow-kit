Wrote `DESIGN-d1.md`. Highlights:

- **Grounding verified by running the code**: reproduced `copy_file`'s silent skip leaving an index that promises uncopied files, `safe_snapshot_path`'s `..`-escape vulnerability, `changed_files` missing deletions, and `sync`'s non-atomic in-place manifest write — each cited by file:line with an explicit override.
- **Reuse**: `scan_files`, `file_state`, `build_manifest`, `changed_files`, `list_snapshots`, `prune_snapshots` (selection logic), `snapshot_disk_usage` — plus a deliberate exploit of `list_snapshots`' `snap-` prefix filter to hide staging/trash dirs.
- **Correctness core**: snapshot completed by atomic directory rename (readers see full-or-nothing), `flock` serialization for run×run, tombstone rename for reader-safe deletion, staging-dir liveness probes for crash recovery, and defined index re-derivation/reporting for corrupt indexes.
- **Budget derived from a live measurement** (2,530 files / 394 MB: 676 MB/s copy, µs-scale scan/stat) → ≤ 10 s for a 1 GB full backup, with growth bounds stated as formulas over N/F/B/C.
