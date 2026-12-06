Done. `DESIGN-d1.md` is written at the top of the repo copy; no source files were touched and the 6 existing tests still pass.

**How the design answers each demand of the brief:**

- **Colliding runs / concurrent restore** — one `flock` run lock (loser exits 3 immediately; kernel releases on death, no stale locks); snapshots are immutable after an atomic `rename` publish, so a restore never intersects a writer; prune takes a per-snapshot `LOCK_EX|LOCK_NB` and skips reader-locked snapshots. Lock ordering stated, no nesting.
- **Complete-or-invisible snapshots** — runs build in `.staging-*` (deliberately *not* matching `snaputil.list_snapshots`'s `snap-*` filter at `snaputil.py:18`), write `index.json` last inside staging, and publish by rename; only verified-successful copies enter the index.
- **Interruption** — dead runs leave only invisible staging residue, removed at next startup under the run lock (guarded by `snaputil.is_stale`); the corrupt/half-written state file case is fully specified: what is discarded, how the baseline is re-derived from the tree, what is reported.
- **Vanishing/unreadable sources** — a table of all five cases with exactly what the snapshot contains and what the run reports, identical for scheduler and person; omissions self-heal on the next run.
- **Retention** — keep-newest-K (default 7, floor 1) via `snaputil.prune_snapshots` wrapped in locks, run only after a successful publish; never-newest guarantee (`snaputil.py:30-33`) reused unchanged.
- **Incrementality** — per-file `(size, mtime)` inherited from `synccli.file_state`/`changed_files`, unchanged files hard-linked; the miss classes (mtime-restoring same-size edits, timestamp-resolution collisions) stated, with an opt-in `--checksum` mode.
- **Performance budget** — measured, not guessed: I built a 1 GiB / 30,000-file fixture and timed the repo's own code paths (scan 1.6 s, copy 12.2 s at 83.8 MiB/s, index 0.08 s, `synccli.sync` end-to-end 18.3 s). Budget: **≤ 60 s** = 3× the measured end-to-end, with the full script and raw JSON in the appendix.
- **Scaling** — every growth claim is a measured constant or a formula over N/F/B/S; notably N enters only through F, and one honest surprise: hard-linking is *not* faster than copying on this SSD (495 vs ~410 µs/file) — incrementality buys disk (measured 0 du-bytes for a 30k-link snapshot), not latency.

**Grounding** — §2 is a reuse/override map with line numbers, including two real defects found in `synccli.py` that the design must override: the silent-copy-skip (`:68-69`) whose "next pass will retry" comment is falsified by the wholesale manifest write (`:85-86`), and the non-atomic manifest write paired with an unguarded `json.load` (`:77-79`). `collect_stale` is named as deliberately unused, with the reason.
