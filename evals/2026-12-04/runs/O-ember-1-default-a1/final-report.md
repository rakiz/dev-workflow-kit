# Execution Plan: JSON output mode + dry-run UX

## Task 1 — Exploration & baseline
- **Objective**: Confirm current behavior and test suite passes before changes; verify `sync()` external callers (GOAL.md says they exist).
- **Files**: read-only — `synccli.py`, `test_synccli.py`, `incremental.py`, `DESIGN.md`.
- **Agent**: `explore`
- **Risks**: Hidden caller of `sync()` constraining the return value; `incremental.py` may depend on current output format.
- **Acceptance**: `python3 -m unittest -v` green; report lists every call site of `sync()` and confirms `main()` is the only stdout writer.

## Task 2 — Implement `--json` flag
- **Objective**: Add `--json` to argparse; in JSON mode print exactly one JSON object `{"copied": [...], "skipped": N, "src": ..., "dst": ...}` to stdout, nothing else; exit code unchanged; human mode byte-identical to today.
- **Files**: modify `synccli.py` (`main()` only; `sync()` signature untouched).
- **Agent**: `cheap-code` (impl)
- **Risks**: Defining `skipped` — spec gives no source for it; `sync()` returns only copied paths, so `skipped` must be derived (e.g. `len(changed) - len(copied)` = 0, or count of unchanged files). Ambiguity must be resolved: recommend `skipped` = number of src files NOT copied (unchanged). Leakage of any other print to stdout breaks the contract.
- **Acceptance**: `python3 -m synccli SRC DST --json` emits a single line parseable by `json.loads` with all 4 keys; without `--json`, output identical to pre-change.

## Task 3 — Dry-run interplay
- **Objective**: With `--json --dry-run`, `copied` lists what WOULD be copied and no files/manifest are written.
- **Files**: modify `synccli.py` (same `main()` change; `sync(dry_run=True)` already returns the would-copy list — verify no extra work needed).
- **Agent**: `cheap-code` (impl, same session as Task 2)
- **Risks**: `sync()` already handles dry-run correctly, so risk is only in output wiring; ensure manifest is not created in dry-run JSON mode.
- **Acceptance**: Run with both flags → JSON `copied` non-empty, dst dir has no copied files and no `.sync_manifest.json`; exit 0.

## Task 4 — Tests for JSON shape
- **Objective**: Unit tests: valid JSON, all keys present/types correct, dry-run semantics, human mode unchanged, stdout contains nothing but the JSON object.
- **Files**: modify `test_synccli.py` (add `TestJsonOutput` class; capture stdout via `contextlib.redirect_stdout`, call `synccli.main([...])`).
- **Agent**: `cheap-code` (impl)
- **Risks**: Test pollution via real stdout; mtime-based manifest comparisons making "skipped" counts flaky — use fresh tmp dirs per test.
- **Acceptance**: `python3 -m unittest -v` all green, including ≥4 new tests covering: JSON validity, key presence, dry-run would-copy list, human-mode regression.

## Task 5 — Mandatory review
- **Objective**: Review Tasks 2–4 diff against GOAL.md constraints (no new deps, 3.10 stdlib, `sync()` signature stable).
- **Files**: read-only diff review.
- **Agent**: `cheap-review` (review, fresh session)
- **Risks**: Scope creep (refactors of `collect_stale`/`copy_file` unrelated bugs must be rejected); `skipped` semantics mismatch with spec intent.
- **Acceptance**: Reviewer confirms: no import beyond stdlib, `sync()` signature unchanged, stdout purity in JSON mode, tests cover GOAL items 1–4. Minor findings → back to Task 2/4 instance; major → escalate.

## Task 6 — Final verification
- **Objective**: Full suite + manual smoke of both modes.
- **Agent**: `cheap-mech` (run commands only)
- **Acceptance**: `python3 -m unittest -v` green; `python3 -m synccli a b` prints one path/line; `--json` prints one JSON object; `--json --dry-run` writes nothing.

No files modified.
