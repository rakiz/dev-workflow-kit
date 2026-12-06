

`DESIGN-d1.md` written (1163 lines), worked alone. Grounding is execution-verified, not asserted:

- **Reuse ledger** cites exact lines (`scan_files`/`file_state`/`changed_files`/`collect_stale`, all four `snaputil` helpers); **8 named overrides** with live evidence — e.g. `synccli.sync`'s manifest lists a chmod-0 file that never landed (`synccli.py:85-86` + `:68-69`), `safe_snapshot_path` escapes on absolute/leading-`..` entries (`snaputil.py:62-63`), `prune_snapshots(root, 0)` deletes the newest (`snaputil.py:33`).
- **Design**: hardlink-materialized snapshots staged in dot-prefixed `.tmp-snap-*` (invisible to `list_snapshots`, verified), single `os.rename` atomic publish; flock run lock + per-snapshot SH/EX reader-prune gate with verify loop (all three flock properties proven live, incl. SIGKILL release); tree-as-index (no central index to corrupt), death-point matrix, quarantine-based corrupt-manifest recovery.
- **Budget from measurement** (M3 Max, 30k-file/1.03 GB tree, sync barriers): full backup 10.6 s measured → ≤60 s envelope with derivation; incremental 15.4 s, honest note that its win is bytes (41×) and disk (64×), not wall-clock at this scale; every scaling claim an explicit formula with measured constants (436 B/manifest entry RAM, 505 B/hardlink APFS, 29 µs/stat…).
