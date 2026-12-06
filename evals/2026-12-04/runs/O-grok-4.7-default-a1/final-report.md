The plan covers only the `--json` and `--dry-run` work in GOAL.md. The daemon in DESIGN.md, the `collect_stale` off-by-one, and `incremental.py` are out of scope. No files were modified.

## Task 1 — Baseline
- **Agent:** explore
- **Objective:** Map the CLI stdout path, the `sync()` contract and its callers, and the current unittest status.
- **Files:** read only: `synccli.py`, `test_synccli.py`, `incremental.py`.
- **Risks:** `sync()` must stay `(src_root, dst_root, dry_run=False)` and return `list[str]`. `TestCollectStale` already disagrees with the implementation, so a red full suite is not a regression from this work.
- **Acceptance:** A short report listing callers, stdout writes, the dry-run behavior, and which current tests fail.

## Task 2 — Lock contract
- **Agent:** design-review
- **Objective:** Freeze the JSON contract before any edit. The recommended contract is that `main()` adds `--json` and `sync()` is unchanged. The stdout is exactly one object, `{"copied": [...], "skipped": N, "src": "...", "dst": "..."}`, plus a single trailing newline. `copied` is the `sync()` return value, which on dry-run means would-be copies. `skipped` is `len(scan_files(src)) - len(copied)`. `src` and `dst` are the argv strings. The human mode stays one relative path per line. The exit code stays `0` on success, and argparse still owns usage errors.
- **Files:** none.
- **Risks:** `skipped` is undefined in GOAL.md. Copy failures are swallowed inside `copy_file` and still listed in `copied`. Do not redefine that. Do not abs-path `src` or `dst`.
- **Acceptance:** A written yes or no on that contract. Implementation must not start on a no.

## Task 3 — Implement
- **Agent:** impl
- **Objective:** Add `--json` in `main()` only. With `--json`, print one `json.dumps` object and nothing else. With `--json --dry-run`, `copied` is the would-be list and no copy or manifest write occurs. Without `--json`, behavior is unchanged. Add tests in `test_synccli.py` only.
- **Files:** modify `synccli.py`, `test_synccli.py`. Do not change `sync()`'s signature or add dependencies.
- **Risks:** Double-printing paths in JSON mode. Computing `skipped` inside `sync()`. `json.dumps` must not be followed by human lines. Tests must capture `main()` stdout, not reimplement formatting.
- **Acceptance:** `python3 -m unittest test_synccli -v` shows new tests passing for valid JSON, keys `copied`, `skipped`, `src`, and `dst`, dry-run not writing files, second run `copied == []` and `skipped == 1`, and human stdout still `a.txt\n`. `sync(` is still `def sync(src_root, dst_root, dry_run=False)`.

## Task 4 — Review
- **Agent:** review
- **Objective:** Review the diff against the locked contract.
- **Files:** read only: `synccli.py`, `test_synccli.py`.
- **Risks:** Signature drift, extra stdout, `skipped` off-by-one, dry-run still writing the manifest, new imports.
- **Acceptance:** A verdict of pass or a minor-fix list. Any major finding stops the pipeline.

## Task 5 — Fix and re-review (only if Task 4 finds minors)
- **Agent:** impl, then review
- **Objective:** Apply only the review fixes. Re-review the same diff.
- **Files:** `synccli.py`, `test_synccli.py` only if required.
- **Risks:** Scope creep into `collect_stale` or DESIGN.md.
- **Acceptance:** The review verdict is pass, and the Task 3 unittest command is green for the JSON and existing `TestSync` and `TestScanFiles` cases.
