Baseline verified (read-only; no files touched): suite is **red** — `test_first_item_stale_is_included` fails (`collect_stale` skips index 0, synccli.py:55). `sync()` returns the copied list; `copy_file` swallows `OSError` (copied can overcount failures); `collect_stale` is dead code; `incremental.py` imports `copy_file` only.

# Execution plan — `--json` + dry-run UX

**Locked facts for all briefs:** `sync(src_root, dst_root, dry_run=False)` signature AND return type stay untouched; no new dependencies; stdout purity in JSON mode; exit code 0 unchanged; human mode one-path-per-line unchanged.

### Task 1 — Baseline & contract confirmation (explore)
- **Objective:** Confirm orchestrator findings at execution time: callers of `sync()`/`copy_file`, `collect_stale` dead-code status, red baseline test, all stdout print sites.
- **Files:** none (read-only).
- **Risks:** stale assumptions if tree drifts.
- **Acceptance:** Report enumerates every `print` site and `sync()` consumer; confirms baseline failure is exactly `test_first_item_stale_is_included`.

### Task 2 — Design note (cheap-design)
- **Objective:** Fix the one open semantic: **`skipped` = number of source files not in `copied` this run** (unchanged/up-to-date), computed in `main()` as `len(scan_files(args.src)) - len(copied)` — no `sync()` change. Specify JSON emission point (`main()`, single `print(json.dumps(...))`), dry-run passthrough, argparse errors stay on stderr. Explicitly document that `copied` inherits the pre-existing unreadable-file overcount (out of scope).
- **Files:** none (design note returned as text).
- **Risks:** `skipped` misread as "failed copies"; temptation to change `sync()` return type.
- **Acceptance:** Note answers GOAL items 1–3 mechanically, with a formula for `skipped` valid in both dry-run and normal mode.

### Task 3 — Design gate (cheap-design-review)
- **Objective:** Critique Task 2 against GOAL constraints (signature stability, stdout purity, exit codes, stdlib-only).
- **Files:** none (read-only).
- **Risks:** rubber-stamp; scope creep into daemon/DESIGN.md territory.
- **Acceptance:** Written verdict; every required change resolved in the design note before impl starts.

### Task 4 — [CONDITIONAL: needs your explicit yes] Baseline repair (cheap-mech)
- **Objective:** Fix off-by-one `range(1, len(items))` → `range(len(items))` in `collect_stale` (synccli.py:55) so the suite is green before the feature lands. Out of GOAL scope — without approval, acceptance everywhere becomes "no NEW failures" instead of "all green".
- **Files:** modify `synccli.py` (one line).
- **Risks:** touching dead code not requested by GOAL.
- **Acceptance:** `PYTHONDONTWRITEBYTECODE=1 python3 -m unittest -v` → 6/6 pass.

### Task 5 — Implementation + tests (cheap-code)
- **Objective:** Add `--json` argparse flag; in `main()`, JSON mode prints exactly `{"copied": [...], "skipped": N, "src": ..., "dst": ...}` once, suppressing per-path lines; dry-run reuses `sync(dry_run=True)` unchanged. Add unit tests: valid single JSON object, exact key set, copied content, skipped count, dry-run lists would-copies AND writes no files/manifest, second-run noop skips all, human-mode regression, exit code 0, stdout has no extra output.
- **Files:** modify `synccli.py` (`main()` only), `test_synccli.py` (new test class).
- **Risks:** accidental `sync()` signature/return change; stray prints; forgetting dry-run must not create dst manifest; overcounted `copied` tempting an out-of-scope "fix".
- **Acceptance:** New tests pass; full suite green (or no new failures if Task 4 declined); smoke `python3 -m synccli <src> <dst> --json --dry-run` stdout parses as exactly one JSON object with the four keys.

### Task 6 — Mandatory review (cheap-review)
- **Objective:** Fresh-lineage review of the Task 5 diff against GOAL contract and locked facts.
- **Files:** none (read-only).
- **Risks:** reviewer resuming old context (must be a fresh session, self-contained prompt).
- **Acceptance:** Findings classified minor/major. Minor → Task 7; major → escalate to strong-code (with user notice), not silent acceptance.

### Task 7 — Review fixes (cheap-code, resume Task 5 instance)
- **Objective:** Apply minor findings only; re-run suite.
- **Files:** `synccli.py`, `test_synccli.py` as flagged.
- **Risks:** fix expanding scope beyond findings.
- **Acceptance:** Findings addressed; suite status unchanged or better; skipped if Task 6 reports clean.

### Task 8 — Final verification matrix (explore)
- **Objective:** Run `PYTHONDONTWRITEBYTECODE=1 python3 -m unittest -v` plus CLI smoke in throwaway temp dirs: all four flag combos (none / `--dry-run` / `--json` / both), capture stdout, assert single parseable JSON object, exact key set, correct skipped count, human mode one-path-per-line, exit code 0 everywhere.
- **Files:** none in repo (temp dirs only).
- **Risks:** pycache/temp litter in repo; verifying only happy path.
- **Acceptance:** Matrix report matches GOAL §1–3 verbatim; suite result stated explicitly.

**Waiting on you:** approve/skip Task 4 (baseline repair). Known issues to record, not fix: `filter_excluded` mutable default, `copy_file` OSError swallow. No commits/pushes planned without authorization.
