Baseline check (read-only): the repo currently has one failing test — `test_first_item_stale_is_included` — in `collect_stale` (synccli.py:55, `range(1, …)` skips the first item), unrelated to GOAL.md. That's worth flagging up front. I did **not** modify anything.

## Execution plan — JSON output mode + dry-run UX

Scope note: GOAL.md covers only the `synccli` CLI (`--json`, `--dry-run` interplay, unchanged human mode, JSON-shape tests). `DESIGN.md` (daemon, v2) and `incremental.py` (v0.2, unused) are explicitly **out of scope** — do not touch them.

### Task 1 — Reconnaissance (explore agent)
- Objective: map every caller of `sync()`, `main()`, and how stdout is consumed (internal callers must be protected from any signature change); confirm `.sync_manifest.json` behavior and whether anything prints besides the per-file lines today.
- Files read: `synccli.py`, `test_synccli.py`, `incremental.py`, plus grep for `sync(` / `main(` / `print(`.
- Agent: **explore**
- Risk: signature-stability requirement is vague — surface the full internal-caller inventory before any change.
- Acceptance: a written list of `sync()` call sites and stdout consumers; "signature must stay stable" confirmed as binding.

### Task 2 — Pin the JSON contract (design-review agent)
- Objective: resolve the spec gaps GOAL.md leaves open, before code exists:
  - exact `skipped` meaning (e.g. files that failed to copy vs. unchanged files)
  - stdout purity: in `--json` mode, the single JSON object is the *only* stdout output (errors/diag → stderr), exit code unchanged
  - whether `skipped` is non-zero in `--dry-run` (nothing is attempted)
  - key order/values (`src`/`dst`: as passed on the CLI, not resolved paths, presumably)
- Files read: GOAL.md, synccli.py, test_synccli.py.
- Agent: **design-review**
- Risk: underspecified spec → implementer invents semantics (biggest risk in this plan). Mitigation is that this task gates implementation.
- Acceptance: a written contract block (exact schema + semantics + exit-code behavior) recorded in the session, agreed by the human before Task 3.

### Task 3 — Implement JSON mode (impl agent — cheap-code)
- Objective: add `--json` to `synccli.py`; in JSON mode print one JSON object `{"copied": [...], "skipped": N, "src": ..., "dst": ...}` on stdout and nothing else; human mode unchanged (one path per line); exit code unchanged. `--dry-run` semantics: `copied` lists what WOULD be copied (reuse existing `sync(dry_run=True)` return). Keep `sync()` signature stable — use an internal helper (e.g. `sync_internal()` returning copied + skipped count) rather than changing the public signature; new tests must not depend on a signature change.
- Files modified: `synccli.py` (only, beyond the below).
- Agent: **impl (cheap-code)**
- Risk: leaking non-JSON output to stdout (e.g. via errors printed to stdout, `print` in copy path); swallowed `OSError` in `copy_file` (synccli.py:68-69) makes "skipped" uncountable unless `copy_file` or caller is touched without changing `sync()`'s signature; dry-run vs. skipped semantics.
- Acceptance: `python3 -m synccli --help` shows `--json`; manual run in `--json` mode yields parseable JSON on stdout (validated); human mode byte-identical to before; `sync()` still callable with existing positional/keyword args (signature unchanged).

### Task 4 — Add unit tests for the JSON shape (impl agent — cheap-code)
- Objective: extend `test_synccli.py` with unit tests: valid JSON output, required keys present, dry-run semantics (`copied` lists what would be copied; nothing written to dst, manifest untouched), and human-mode behavior unchanged. Drive `main()` with captured stdout rather than subprocess (keeps tests stdlib-only, fast).
- Files modified: `test_synccli.py`.
- Agent: **impl (cheap-code)**
- Risk: tests that only test the happy path; tests coupled to stdout-print order (JSON key order can vary across Python versions — assert on parsed dict, not raw string).
- Acceptance: new tests pass; `python3 -m unittest -v` shows all new JSON-mode tests green; tests do not touch human-mode behavior.

### Task 5 — Review (cheap-review agent)
- Objective: review the diff (synccli.py + test_synccli.py) against Task 2's contract: stdout purity, signature stability, no new dependencies, stdlib-only, human-mode unchanged, exit codes, test quality.
- Files read: diff, synccli.py, test_synccli.py.
- Agent: **review (cheap-review)**
- Risk: silently-passing review on a spec that was never nailed down (gate on Task 2).
- Acceptance: review verdict recorded; any major finding sent back to impl before merge.

### Task 6 — Resolve the pre-existing failing test (human decision + cheap-mech fix)
- Objective: decide what to do with `test_first_item_stale_is_included` failing today (`collect_stale` range bug, synccli.py:55). Two options: (a) fix the one-line bug and its test — out of GOAL scope, flag it to the human first; (b) leave it failing, recorded in the report.
- Files modified: `synccli.py` (one line) or none, per human decision.
- Agent: **explore/cheap-mech** (fix) after human approval.
- Risk: touching dead `collect_stale` code beyond GOAL's scope; silently "fixing" by weakening the test — must not happen.
- Acceptance: either a green full suite with the fix explicitly approved by the human, or a documented note that this test remains failing and out of scope.

### Task 7 — Final verification (impl/explore agent — read-only)
- Objective: full suite green (or documented failures), end-to-end dry-run + JSON run against a temp dir, exit code confirmed, README/help consistent.
- Agent: **explore**
- Acceptance: `python3 -m unittest -v` output recorded; `python3 -m synccli src dst --json --dry-run` output pasted and parsed; human mode unchanged.

### Gate / human decision points (do not auto-resolve)
1. Exact `skipped` semantics and dry-run `skipped` value (Task 2).
2. Whether the `collect_stale` failing test gets fixed (Task 6) — needs explicit approval since it's outside GOAL.
3. Whether `README.md` is updated to document `--json`/`--dry-run` (GOAL is silent; plan keeps it out of scope unless you say otherwise).

Nothing has been modified; no files, commits, or test runs beyond the read-only baseline were made.
