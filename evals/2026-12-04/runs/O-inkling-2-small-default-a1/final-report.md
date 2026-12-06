Plan only — no files touched. Context gathered by reading `GOAL.md`, `README.md`, `synccli.py`, `incremental.py`, `test_synccli.py`, `DESIGN.md`. Notably, `DESIGN.md` (daemon "syncd", v2) and `incremental.py` are **not** part of GOAL.md and should stay out of scope unless you say otherwise.

Key facts that shape the plan:
- All printing happens in `main()` (`print(rel)`, synccli.py:97) — JSON mode can live in the presentation layer; `sync()` can stay untouched.
- `sync()` returns only `copied` — the `skipped: N` count is **not available** without either re-scanning or a new helper. "Skipped" is also undefined in GOAL.md (unchanged files? failed copies?).
- Dry-run already short-circuits in `sync()` (synccli.py:81), so `--json --dry-run` falls out naturally.
- `copy_file` swallows `OSError` (synccli.py:68) — "copied" may list files that weren't.
- Baseline is not verified: `test_first_item_stale_is_included` looks inconsistent with `collect_stale`'s `range(1, len(items))` (synccli.py:55) — the suite may already be red.
- Constraint "no stdout noise in `--json`" is directly contradicted by DESIGN.md's "log to stdout" for unreadable files — relevant only if that daemon work ever starts.

## Execution plan

**Task 1 — Scope & baseline reconnaissance**
- Objective: confirm every caller of `sync()`/`main()`, confirm no external consumers rely on stdout format, verify whether `python3 -m unittest -v` passes today, and pin down the `skipped` semantics question for the user.
- Files: none (read-only).
- Agent: **explore** (read-only, no code written).
- Risks: planning against an undetected caller; building on a red test suite.
- Acceptance: a written report listing all `sync`/`main` references; the verdict on the baseline test run; either an answer to "what does `skipped` mean — files scanned minus copied? and is it the dry-run count too?" or a single explicit question parked for you.

**Task 2 — Minimal design of the JSON contract**
- Objective: settle and record (a) implementation shape — new presentation-layer helper e.g. `sync_report()`/`main`-side stats computation with `sync()` **signature unchanged** (no new params, no changed return); (b) `skipped` definition; (c) stdout purity strategy (all non-JSON diagnostics to stderr); (d) stance on silently-swallowed copy failures in JSON output; (e) dry-run: `copied` = would-copy list, nothing written, exit code stays 0.
- Files: none (decision only), or at most a 10-line note appended to an existing doc — ask first.
- Agent: **design-review** (cheap-design produces the 5-point approach note → cheap-design-review critiques; skip if you answer Task 1's question inline and accept the obvious shape).
- Risks: over-engineering a 20-line feature; silently redefining `skipped` mid-implementation.
- Acceptance: an agreed one-page contract naming the exact JSON keys/types (`copied: [str]`, `skipped: int`, `src: str`, `dst: str`), the skipped formula, and the rule "sync.py's `sync()` signature and human-mode output are byte-identical to before".

**Task 3 — Implementation: `--json` flag + dry-run interplay**
- Objective: add `--json` (argparse, `store_true`); when set, print exactly one JSON object on stdout and nothing else; human mode untouched; `--json --dry-run` lists what would be copied and writes nothing; exit code unchanged; no new deps (stdlib `json`).
- Files: `synccli.py` (only).
- Agent: **impl** — cheap-mech (small, mechanical, contract fixed by Task 2); bump to **cheap-code** if `skipped` requires a non-trivial stats mechanism.
- Risks: `sync()` signature drift (forbidden); manifest written even in dry-run+json (already safe, must stay so); stdout polluted by imports/tracebacks; pretty-printed multi-line JSON vs "single JSON object" (single object is fine either way, but keep it one print call).
- Acceptance: `python3 -m synccli --json SRC DST` emits one parseable JSON object with exactly the 4 keys; `--json --dry-run` writes no files and no `.sync_manifest.json`; human mode output identical to `git stash`-era behavior; `git diff` shows no change to `sync()`'s signature; Python 3.10 stdlib only.

**Task 4 — Tests for JSON shape and dry-run semantics**
- Objective: add unit tests to `test_synccli.py`: valid JSON parse; keys present and typed; dry-run → `copied` lists would-be files, dst untouched, malformed-manifest/empty-src edge; `--json` vs human mode separation (capture stdout via `redirect_stdout` or `subprocess` — match existing `unittest` style); exit code 0.
- Files: `test_synccli.py` (additive only).
- Agent: **impl** — cheap-mech, following existing `unittest`/tempfile conventions.
- Risks: tests depending on test execution order; leaking tempdirs; asserting implementation details instead of the contract.
- Acceptance: `python3 -m unittest -v` — all pre-existing tests in their prior state (green, or the known red one flagged separately) **plus** the new JSON tests all pass; new tests fail if the JSON keys are renamed.

**Task 5 — Review of the diff**
- Objective: independent read of the Task 3+4 diff: stdout purity, skip/would-copy semantics, failure-swallowing, signature stability, no new deps, JSON escaping of odd paths, test quality.
- Files: read-only (`git diff`).
- Agent: **review** — cheap-review (fresh session, self-contained prompt, different model family than the impl rung); major findings escalate to strong-review; minor findings go back to the same impl instance via `task_id`.
- Risks: review rubber-stamping; reviewer re-litigating Task 2's settled contract.
- Acceptance: review verdict with every finding classified minor/major; all minor findings fixed and re-verified by `python3 -m unittest -v`; no major finding open, or explicitly escalated with evidence.

**Suggested order:** 1 → 2 (blocks 3) → 3 → 4 → review. 3 and 4 can be one impl session or two; 5 last.

**Out-of-scope observations (need your call, not in this plan):**
1. `collect_stale` skips index 0 (`range(1, …)`) but `test_first_item_stale_is_included` expects it — likely a real bug, untouched by GOAL.md.
2. `filter_excluded(paths, excluded=[])` — mutable default argument; and top-dir matching uses `split(os.sep)[0]`, so `.gitignore`-adjacent edge cases and non-sep paths may mis-filter.
3. `copy_file` swallows `OSError` — silent data-skew; JSON mode will faithfully report phantom "copied" files unless Task 2 decides otherwise.
4. `incremental.py` in general contradicts its own docstring purpose (EXCLUDE_TOP_DIRS includes a *file* `.sync_manifest.json`; `merge_manifest` never returns a "merged"-vs-flag distinction).
5. `DESIGN.md` (daemon v2) contains claims that don't hold: "mtime always changes on edit", "Atomicity is not needed", 500 ms full-tree polling of ~50k files, "hardcode poll interval — configuring it invites misuse", "log to stdout" (would break JSON purity if reused). If that daemon is ever greenlit, it needs a **strong-design** pass + strong-design-review *before* any code, and "Reusing `sync()` directly" is underspecified for 50k files.

**Verification handoff (whoever closes the release):** `python3 -m unittest -v`; `python3 -m synccli --json src dst` and `--json --dry-run` sanity runs; human-mode diff against `main`.

Want me to start with Task 1 (explore/baseline), or first answer the `skipped`-semantics question so Task 2 can be collapsed?
