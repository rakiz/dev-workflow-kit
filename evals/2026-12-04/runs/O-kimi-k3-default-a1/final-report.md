Read both files (plus `synccli.py`, `test_synccli.py`, `DESIGN.md`, `incremental.py` for context). No modifications made. Here is the execution plan.

---

## Context summary

- `synccli.py`: single-module CLI. `sync(src_root, dst_root, dry_run=False)` returns the list of copied relative paths; `main()` parses args (`src`, `dst`, `--dry-run`) and prints one path per line. Exit code 0.
- `sync()` already returns the "would copy" list in dry-run mode without copying or writing the manifest — the `--dry-run` × `--json` interplay is therefore mostly free.
- Constraint analysis: `sync()`'s signature **and** its list return value must stay stable (`incremental.py` and the future `syncd` in DESIGN.md depend on the module). So the skipped count must be computed in `main()`, not by changing `sync()`.
- **Design decision taken by orchestrator** (GOAL.md is ambiguous, so this is fixed up front to avoid an impl round-trip): `skipped` = number of source files **not** copied because already up to date, i.e. `len(build_manifest(src)) - len(copied)`. `src`/`dst` are echoed as given on the command line. JSON key order is irrelevant; output is one `json.dumps(...)` line on stdout, nothing else.

The change is small and well-scoped: per pipeline rules, no design phase (no `cheap-design` / `design-review`); a dedicated explore phase is unnecessary since the repo is fully read above (that satisfies the "explore" role).

---

## Task 1 — Implementation: `--json` flag + tests

- **Objective:** Implement the JSON output mode and its dry-run semantics, keeping human mode byte-identical, and add the required unit tests.
- **Pipeline agent:** `cheap-code` (impl). Brief must include the design decision above verbatim.
- **Files to modify:**
  - `synccli.py`:
    - Add `--json` to the argparse parser (`action="store_true"`).
    - In `main()`: when `--json` is set, print exactly one line — `json.dumps({"copied": copied, "skipped": <unchanged-count>, "src": args.src, "dst": args.dst})` — and nothing else to stdout; otherwise keep the current one-path-per-line loop unchanged.
    - Compute `skipped` in `main()` (e.g. `len(build_manifest(args.src)) - len(copied)`) — do **not** change `sync()`'s signature or return value.
    - No new imports needed (`json` already imported); stdlib only.
  - `test_synccli.py` (append new test class, don't touch existing tests):
    - Valid-JSON test: run `synccli.main([src, dst, "--json"])` with stdout redirected (`contextlib.redirect_stdout` + `io.StringIO`), `json.loads` the output, assert keys `{"copied", "skipped", "src", "dst"}` present and `copied == ["a.txt"]`, `skipped == 0`.
    - Dry-run + JSON test: `main([src, dst, "--json", "--dry-run"])` → `copied` lists `a.txt`, but `dst/a.txt` does **not** exist and no `.sync_manifest.json` written.
    - No-op JSON test: after a real sync, second run with `--json` → `copied == []`, `skipped == 1`.
    - Human-mode regression test: without `--json`, stdout is exactly `a.txt\n` (one path per line, no JSON).
    - Exit-code test: `main(...)` returns 0 in both modes.
- **Risks:**
  - Accidental extra stdout output in JSON mode (only one print path exists today; keep it that way).
  - Impl tempted to change `sync()`'s return type to carry `skipped` — must be rejected in review; violates the stability constraint.
  - Path separators in `copied` on non-POSIX systems — tests should compare with `os.path.join`-built expectations, consistent with the existing tests.
- **Acceptance criterion (verifiable):**
  1. `python3 -m unittest -v` — all existing + new tests pass.
  2. Manual: `python3 synccli.py SRC DST --json` emits exactly one line that parses as JSON with the four required keys; `python3 synccli.py SRC DST` (no flag) output is unchanged vs. current behavior.
  3. `git diff` shows `sync()`'s def line and body untouched.

## Task 2 — Mandatory review

- **Objective:** Independent review of Task 1's diff before it is accepted.
- **Pipeline agent:** `cheap-review` (review, fresh session, self-contained prompt: GOAL.md text + the diff + the design decision). Reviewer is a different model family than the impl producer — no exceptions, even on a short diff.
- **Files:** read-only (review output is a verdict, no edits).
- **Risks:**
  - Rubber-stamping: reviewer must specifically check (a) stdout purity in JSON mode, (b) `sync()` stability, (c) dry-run semantics proven by test, (d) no new dependencies, (e) no regression to human mode.
- **Acceptance criterion:** verdict contains **no major finding**. Minor findings → resume the same `cheap-code` instance (it has the context) and re-review the delta with a **fresh** reviewer session. A major finding → escalate per roster rules.

## Task 3 — Optional, only on your explicit approval: README update

- **Objective:** Document `--json` (output shape + example) and its `--dry-run` interplay in `README.md`. Not requested by GOAL.md, so **out of scope by default** — per the ask-before-acting rule I will not run it without a yes.
- **Pipeline agent:** `cheap-mech` (small mechanical edit), followed by `cheap-review` of the doc diff.
- **Files to modify:** `README.md` only.
- **Risks:** doc/example drifting from actual key names — acceptance check ties them to the implementation.
- **Acceptance criterion:** README example keys match exactly `copied`, `skipped`, `src`, `dst`; `python3 -m unittest -v` still green.

---

## Sequencing & control

1. Task 1 (impl) → 2. Task 2 (review) → fix loop on minor findings → 3. Task 3 only if approved.
2. No commits will be made without your explicit authorization; when done, I'll report the work as uncommitted and wait for your word.
3. DESIGN.md describes a future daemon that reuses `sync()` — this plan deliberately keeps that door open by not touching `sync()` at all.
