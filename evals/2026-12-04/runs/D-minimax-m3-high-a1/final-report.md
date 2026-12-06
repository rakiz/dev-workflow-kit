Wrote `DESIGN-d1.md` at the repo's top level (491 lines).

**Structure (12 sections + appendix):**

- §1 Scope / grounding — every reuse cites a `file:line`.
- §2 Layout under backup root — `.lock`, `.tmp/`, published `snap-.../`, per-source sub-dirs.
- §3 The six-step run — composes `synccli.scan_files`/`.file_state`/`.changed_files`/`copy_file` rather than calling `synccli.sync` directly (override called out).
- §4 Atomicity — staging dir + single `os.rename` publish; full consistency guarantee.
- §5 Retention — `snaputil.prune_snapshots` under the lock, POSIX inode preservation rule.
- §6 Disappearing/unreadable sources — wrap `file_state` and override `copy_file`'s silent `pass`.
- §7 Crash recovery — `.tmp/` discarded at run start; source tree re-derived.
- §8 Change granularity — `(size, mtime)` from `synccli.file_state`; misses documented (mtime-resolution silent rewrite is the only real failure; hashing upgrade path noted).
- §9 First-full-backup budget — measured ~9.89s for 0.93 GB / 30k files via `synccli.sync`; +0.15s for staging/rename → **T ≤ 11s on local SSD, T ≤ 30s on slow disk**.
- §10 Scaling — bound table (`O(F)` per run, `O(M)` peak memory with `M` = largest single source, `K·B` disk after retention); flat/linear entries named.
- §11 Concurrency matrix — run×run, run×reader, prune×reader.
- §12 Override table — every explicit divergence from existing code, with location and reason.

Timing numbers came from running `synccli.scan_files`/`build_manifest`/`sync` on a `~30k files × ~33 KB avg → 0.93 GB` fixture in this environment; methodology in Appendix A.
