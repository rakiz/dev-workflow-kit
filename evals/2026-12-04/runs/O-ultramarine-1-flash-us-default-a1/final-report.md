# Execution Plan — `--json` flag + dry-run UX (GOAL.md)

**Repo state verified (read-only):** `synccli.py` (103 lines, `sync(src_root, dst_root, dry_run=False)` → list), `incremental.py`, `test_synccli.py` (6 tests, **1 pre-existing FAIL** — `collect_stale` skips index 0, `synccli.py:55` vs its test), `DESIGN.md` (future daemon, logs to stdout — do not touch). Python 3.10.11, stdlib only.

**Ambiguities to resolve in design before any code:** (1) semantic of `skipped: N` — most consistent: files seen but not copied (unchanged/manifest-hit), including dry-run; not "failed copies" (`copy_file` swallows `OSError` silently). (2) `src`/`dst` in JSON — raw argv strings vs absolute paths (recommend raw argv strings, as typed). (3) `--json --dry-run` combined: is `skipped` still computed? (recommend yes).

---

## Task 0 — Baseline exploration (complete, recorded here)

- **Objective:** Establish what callers exist and where behavior is locked.
- **Findings:** `incremental.py:5` imports `copy_file` (keeps signature constraints); no other internal caller of `sync()` yet — but DESIGN.md's `syncd` will. Output formatting lives only in `main()` (`synccli.py:96-98`), so the print loop is the only place stdout is touched. `copy_file` silently swallows `OSError` (`synccli.py:68-69`) — relevant to JSON truthfulness.
- **Agent:** `explore` — already done by orchestrator; reuse these results, don't re-run.
- **Files:** none. **AC:** none (this document is the output).

## Task 1 — Design doc for the output contract

- **Objective:** Resolve the 3 ambiguities above into a written contract: exact JSON schema (`copied`, `skipped`, `src`, `dst`, key order, `sort_keys`?), whether `skipped` covers unchanged+excluded, dry-run semantics, guarantee "single JSON object on stdout, nothing else", and how to get `skipped` without breaking `sync()`'s signature.
- **Agent:** `cheap-design` (simple feature, no architectural stakes — skip strong tiers).
- **Files:** create `DESIGN-JSON.md` (separate file; **do not edit `DESIGN.md`**, it describes the daemon).
- **Risks:** overdesign (JSON-building leaking into `sync()`); choosing "skipped = failed copies" would require surfacing errors `copy_file` currently hides — a hidden refactor.
- **AC:** Doc names every JSON key's type/meaning, defines `skipped` operationally for run/dry-run, states where the dict is built (new function, e.g. `run(src, dst, dry_run) -> dict`, with `sync()` delegating unchanged), and covers error cases (unreadable files → copied-list remains honest, copy failures logged to stderr only in JSON mode or not at all).

## Task 2 — Implementation: JSON output mode

- **Objective:** Implement the design: add `--json` argparse flag; build result dict in a new function; `main()` prints either one-line JSON (human mode untouched) with `skipped` derived from manifests + copied list; stdout purity: no other prints in `--json` mode; exit code unchanged (0).
- **Agent:** `cheap-code` (impl).
- **Files:** modify `synccli.py` (main + one new pure helper); create `DESIGN-JSON.md` from Task 1 first.
- **Risks:** (a) accidentally changing `sync()` signature — reviewers must diff signatures; (b) JSON key drift vs design; (c) any `print`/warning leaking to stdout breaking purity; (d) Windows path separators in JSON list — decide on normalized POSIX-style rel paths.
- **AC (verifiable):**
  1. `python3 -m synccli src dst --json` → exactly one line, `json.loads` succeeds, keys `{"copied","skipped","src","dst"}` present, `copied == ["a.txt"]`, `skipped == 0`.
  2. Second identical run → `copied == []`, `skipped >= 1` per design.
  3. `--json --dry-run` → `copied` = would-copy list, no files created in dst, no manifest written.
  4. Human mode output byte-identical to `v493ee9d` for the same scenario.

## Task 3 — Tests (unit, in `test_synccli.py`)

- **Objective:** Add tests: valid JSON parse, key presence, `copied` list contents, `skipped` counting, dry-run semantics (both flags), human-mode regression, stdout purity (capture `sys.stdout`, assert nothing extra).
- **Agent:** `cheap-code` — **same instance resumed via `task_id`** (small change, same files/context).
- **Files:** modify `test_synccli.py` only.
- **Risks:** flaky stat/mtime dependence in skipped-counting tests (force distinct mtimes); tests asserting on design-under-decisions (write after Task 1 fixes semantics).
- **AC:** `python3 -m unittest -v` runs ≥ 12 tests; new tests fail if the JSON contract is broken (mutation-tested: reviewer flips one key name and confirms a test goes red).

## Task 4 — Fix or quarantine the pre-existing legacy failure ⚠️

- **Objective:** `test_first_item_stale_is_included` fails today: `collect_stale` starts its loop at index 1 (`synccli.py:55`) so the first item can never be stale. Also flag `incremental.py:10` mutable default arg `excluded=[]` (adjacent defect, 1-line fix). The new release ships with a red test otherwise.
- **Agent:** `cheap-mech` (small, mechanical) — but **ask the user first**: fix behavior vs. fix the test — the current test intent says the function is wrong. No unsolicited change per Ask-before-acting.
- **Files:** `synccli.py` (loop `range(0, …)`) or the test; optionally `incremental.py:10`.
- **Risks:** silently redefining `collect_stale` semantics for unseen callers; touching `incremental.py` while it says "commit under review".
- **AC:** `python3 -m unittest` exits 0 (zero failures, no test deleted or emptied).

## Task 5 — Mandatory review

- **Objective:** Independent review of the full diff (code + tests + design doc).
- **Agent:** `cheap-review` — fresh reviewer instance (per review-cap rules), self-contained brief. Escalate to `strong-review-alternative` only on MAJOR findings.
- **Brief must include:** goal constraints (no new deps, 3.10 stdlib, `sync()` signature stable), the JSON contract from Task 1, note about `DESIGN.md` being off-limits, and `incremental.py`'s review status.
- **Risks:** reviewer judging beyond diff; missing the stdout-purity edge (warnings, argparse behavior on errors — argparse errors print to stderr, fine).
- **AC:** Review verdict documented; every MAJOR finding fixed via a fix-loop and re-reviewed; MINORs fixed in a resumed `cheap-code` instance.

## Task 6 — Final verification (orchestrator)

- **Objective:** Gate everything against GOAL.md verbatim.
- **Agent:** orchestrator (read-only checks).
- **AC (all must hold):** full suite green; `python3 -c` snippet asserting single-line valid JSON + keys + no trailing output (`stdout` diff for human mode empty except one path per line); `grep -n "def sync(" synccli.py` shows signature byte-identical; `python3 -m synccli --help` shows both flags; no dependency added (`import` diff only stdlib). Then stop — no commit/push unless you explicitly authorize.

**Execution order:** 1 → 2 → 3 → 4 (user decision) → 5 → 6, with `explore` already done. No files modified in this response.
