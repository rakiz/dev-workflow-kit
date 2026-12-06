### Execution Plan: `synccli` `--json` Output & `--dry-run` Interplay

#### Task 1: Codebase & Caller Audit
- **Objective:** Confirm baseline test health, locate all internal callers of `sync()` and `main()`, and verify how `skipped` should be derived without altering `sync()`'s signature or return value.
- **Files to create/modify:** None (read-only).
- **Pipeline agent:** `explore`
- **Risks:** Missing an internal caller of `sync()` or misinterpreting `skipped` (e.g., total scanned files minus `copied` vs. unreadable files).
- **Verifiable acceptance criterion:** Baseline `python3 -m unittest -v` output recorded, all `sync()`/`main()` call sites listed, and `skipped` calculation strategy confirmed.

#### Task 2: Interface & Edge-Case Design Check
- **Objective:** Validate the design for computing `skipped` (e.g., an internal helper returning `(copied, total_count)` used by `main()` while `sync(src_root, dst_root, dry_run=False)` continues to return `list[str]`), confirm `src`/`dst` JSON serialization, and verify stdout purity under `--json` + `--dry-run`.
- **Files to create/modify:** None (read-only).
- **Pipeline agent:** `design-review`
- **Risks:** Breaking `sync()`'s signature or return type for internal callers; TOCTOU mismatch if `src` is scanned twice instead of once.
- **Verifiable acceptance criterion:** Approved design note confirming `sync()` signature/return stability, exact `skipped` semantics, and `--json` + `--dry-run` contract.

#### Task 3: Implement `--json` Flag & `--dry-run` Interplay
- **Objective:** Add `--json` to `argparse` in `main()`, compute `skipped`, and print a single JSON object `{"copied": [...], "skipped": N, "src": ..., "dst": ...}` to stdout when `--json` is set (preserving human one-path-per-line output otherwise and unchanged exit codes), using Python 3.10 stdlib only.
- **Files to create/modify:** `synccli.py` (modify).
- **Pipeline agent:** `impl`
- **Risks:** Extra output leaking to stdout in `--json` mode; breaking `sync()` signature/return value; introducing non-stdlib imports.
- **Verifiable acceptance criterion:** `python3 -m synccli <src> <dst> --json` and `python3 -m synccli <src> <dst> --json --dry-run` each emit a single valid JSON object on stdout with keys `copied`, `skipped`, `src`, `dst` and exit `0`; human mode output is unchanged.

#### Task 4: Add Unit Tests for JSON Mode & Dry-Run Semantics
- **Objective:** Add unit tests to `test_synccli.py` covering valid JSON output, presence/types of `copied`, `skipped`, `src`, `dst`, `skipped` count on incremental/no-op syncs, `--json --dry-run` semantics (lists what would be copied without writing files or `.sync_manifest.json`), and unchanged human mode output.
- **Files to create/modify:** `test_synccli.py` (modify).
- **Pipeline agent:** `impl`
- **Risks:** Tests missing `--dry-run` + `--json` interaction or failing to assert that stdout contains only a single JSON object.
- **Verifiable acceptance criterion:** `python3 -m unittest -v` passes all existing and new tests with exit code `0`.

#### Task 5: Final Code & Test Review
- **Objective:** Audit `synccli.py` and `test_synccli.py` diffs against all `GOAL.md` requirements and constraints (Python 3.10 stdlib only, stable `sync()` signature, stdout purity, `--dry-run` interplay, test coverage).
- **Files to create/modify:** None (read-only).
- **Pipeline agent:** `review`
- **Risks:** Uncaught edge cases (empty `src`, repeat `--dry-run`, non-zero exit behavior) or subtle regression in human mode.
- **Verifiable acceptance criterion:** Review completes with zero unresolved major findings, and `python3 -m unittest -v` and `python3 -m synccli --help` succeed cleanly.
