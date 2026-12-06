`DESIGN-d1.md` written. Highlights:

- **Grounded**: reuses `scan_files`/`build_manifest`/`changed_files`/`file_state`/`collect_stale` and `snaputil` listing/sizing, with line-cited overrides — including two verified bugs: `copy_file`'s silent skip yields a manifest promising uncopied files (reproduced), and `safe_snapshot_path` demonstrably lets absolute and `..` paths escape.
- **Design**: flock single-writer, staging dir + atomic rename publish (invisible to `list_snapshots` until complete), hard-linked incrementals, retire-then-reap pruning, index re-derived via `build_manifest` on corruption.
- **Measured budget**: full 1 GiB/25k-file backup ran in 9.8 s on this machine → 60 s budget with derivation; unchanged run ~10 s; all N/F/B scaling claims carry explicit bounds.

Existing test suite passes (6/6); no code touched, benchmark tree cleaned up.
