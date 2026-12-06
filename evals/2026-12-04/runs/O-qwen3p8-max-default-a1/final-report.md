

# Execution plan — `--json` + `--dry-run` UX for synccli

**Key spec gap (drives task 2):** GOAL.md requires `"skipped": N`, but `sync()` only returns copied paths, silently swallows copy failures (`copy_file`, synccli.py:68), and its signature must stay stable — so `skipped` has no source today. Also suspected pre-existing red test: `collect_stale` loops `range(1, …)` (synccli.py:55) but `test_first_item_stale_is_included` expects item 0 included.

---

**Task 1 — Baseline & caller inventory**
- Agent: **explore**
- Objective: run `python3 -m unittest -v`, record which tests pass/fail *before* any change; inventory all callers/importers of `sync()` and `copy_file()` (test_synccli.py, incremental.py:5, future `syncd` per DESIGN.md:31); list every stdout-write site in `main()`/`sync()`.
- Files: none (read-only).
- Risks: baseline already red (collect_stale off-by-one) → new failures would be indistinguishable; a missed `sync()` caller constrains the design silently.
- Acceptance: written report with exact failing-test list at HEAD, caller list, stdout-write list.

**Task 2 — Ratify the output contract & `skipped` design**
- Agent: **design-review** (orchestrator proposes, reviewer critiques/blesses)
- Objective: settle, before code: (a) `skipped` semantics — proposed: files selected for copy whose copy failed (0 in dry-run); (b) mechanism respecting "stable `sync()` signature" — proposed: `copy_file` returns bool (ignored by existing callers, safe per task 1), new `sync_report(src, dst, dry_run=False) -> dict`, `sync()` untouched as a thin wrapper; (c) stdout purity rule: in `--json` mode exactly one `json.dumps` print, everything else to stderr; exit code 0 as today; (d) human mode byte-identical.
- Files: none modified; decision recorded in the task brief (no new doc unless requested).
- Risks: strict reading of "signature stable" might forbid even adding `sync_report` — reviewer must confirm the wrapper approach; `skipped` semantics guess could mismatch release notes.
- Acceptance: reviewer verdict = approved (or amended contract), covering (a)–(d) explicitly.

**Task 3 — Implement `--json` + tests**
- Agent: **impl** (cheap-code; escalate to strong-code only on 2+ stalled attempts)
- Objective: per ratified contract: add `--json` to argparse in `main()` (synccli.py:90-99); `copy_file` returns success bool; add `sync_report()`; JSON mode prints only `{"copied": [...], "skipped": N, "src": ..., "dst": ...}`; `--dry-run --json` lists would-copy files with `skipped: 0`; human mode unchanged; add unit tests to test_synccli.py: valid JSON (json.loads on captured stdout), exact key set, dry-run semantics, stdout purity, human mode regression.
- Files: modify `synccli.py`, `test_synccli.py`. Do **not** touch incremental.py or fix pre-existing bugs (out of scope; report them instead).
- Risks: scope creep into the collect_stale/filter_excluded bugs; accidentally changing `sync()` return type breaks incremental.py and existing tests; stray print breaking stdout purity.
- Acceptance: `python3 -m unittest -v` shows all *new* tests pass and no test that passed at baseline (task 1) now fails; `python3 -m synccli src dst --json | python3 -m json.tool` succeeds and prints only the object; `git diff` shows `sync()` signature/return unchanged.

**Task 4 — Review the diff**
- Agent: **review** (cheap-review, fresh session, self-contained brief)
- Objective: verify against GOAL.md line-by-line + task-2 contract: single-object stdout, key names exact, exit code, dry-run interplay, no new deps/imports beyond stdlib, Python 3.10 compat, `sync()` stability, incremental.py `copy_file` usage unaffected, test quality (asserts shape, not just no-crash).
- Files: none (read-only).
- Risks: reviewer rubber-stamps stdout purity without checking error paths (argparse errors, unreadable src) → require explicit check that non-JSON output goes to stderr only.
- Acceptance: verdict with findings classified minor/major; zero major findings, minors fixed via resumed impl instance (task_id) before task 5.

**Task 5 — Final verification & handoff**
- Agent: **explore** (verification runner, read-only)
- Objective: re-run full suite; manual smoke matrix: `{--json, no-flag} × {--dry-run, real run}` on temp dirs — check JSON parseability, `copied` contents, human output one-path-per-line, exit codes 0; confirm no repo modifications beyond synccli.py/test_synccli.py.
- Files: none.
- Risks: environment-side flakiness (mtime granularity) misread as regression.
- Acceptance: full suite result identical-or-better than task-1 baseline plus all new tests green; smoke matrix passes 4/4; report delivered.

Escalation path: impl stall → strong-code; major review finding → strong-code (different family reviews). Pre-existing bugs (collect_stale, `filter_excluded` mutable default) are reported to you, not fixed, unless you authorize a follow-up task.
