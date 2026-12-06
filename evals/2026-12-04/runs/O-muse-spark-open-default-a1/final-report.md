# Execution Plan — JSON output mode + dry-run UX (next release)

Source: `GOAL.md:1-14`, `README.md:1-7`, `synccli.py:1-103`, `test_synccli.py:1-55`, `DESIGN.md:1-31`, `incremental.py:1-40`. No files modified.

## Task 0 — Exploration & Baseline Capture

*   **Objective:** Establish current behavior, CLI contract, and test harness before changes. Confirm `synccli.py:72-99` (`sync()` returns `List[str]`, `main()` prints one path/line, handles `--dry-run`), how `test_synccli.py:35-52` exercises `sync()`, and that `README.md:6` documents `python3 -m unittest -v`.
*   **Files to create/modify:** None (read-only). Artifacts from run: baseline `python3 -m synccli --help`, `python3 -m unittest -v` log, manual dry-run vs real sync file-system checks in `tmpdir`.
*   **Pipeline agent:** `explore` (fast read-only codebase exploration; no code changes).
*   **Risks:** Misreading `skipped` semantics (GOAL defines shape `{"copied": [...], "skipped": N, "src": ..., "dst": ...}` but does not define `skipped` formula); missing that `sync()` is called by internal callers so signature must stay `sync(src_root, dst_root, dry_run=False)` per `GOAL.md:14`.
*   **Verifiable acceptance criterion:** Written baseline note exists: (a) current `main()` prints 1 path/line on stdout, (b) `sync()` signature captured verbatim from `synccli.py:72`, (c) existing 5 unittest cases pass (`TestScanFiles`, `TestCollectStale` ×2, `TestSync` ×2).

## Task 1 — Design Review: JSON Contract & `skipped` Definition

*   **Objective:** Lock the ambiguous parts of `GOAL.md:5-10` before coding. Decide: `skipped = len(src_manifest) - len(copied)` vs `len(old_manifest)`-based vs `scanned - copied`; whether `src`/`dst` in JSON are raw `args.src`/`args.dst` or absolute/normalized; whether `copied` is sorted; stdout exclusivity rule (no other prints in `--json` mode, logs to `stderr`); exit code unchanged; interaction of `--json` + `--dry-run` (dry-run must NOT write manifest nor copy, `copied` = would-copy).
*   **Files to create/modify:** None (text-only review of `GOAL.md:5-10` against `synccli.py:72-99` and `DESIGN.md` daemon context). Output: short decision doc / comments on PR.
*   **Pipeline agent:** `design-review` (read-only critique before code; cheap to change here).
*   **Risks:** Implementing without this causes rework: wrong `skipped` breaks tests that will be added in Task 4; printing diagnostics to stdout in json mode violates `GOAL.md:6-7`.
*   **Verifiable acceptance criterion:** Review comment explicitly states `skipped` formula, `src`/`dst` representation, and stdout/stderr rule, approved by owner; downstream impl tasks reference it.

## Task 2 — Implement `--json` Flag (Human Mode Preserved)

*   **Objective:** Add `parser.add_argument("--json", action="store_true")` in `synccli.py:90-95`. In `main()`, branch: if `args.json` → `json.dump({"copied": copied, "skipped": <decided>, "src": args.src, "dst": args.dst}, sys.stdout)` + single newline, no per-file loop; else preserve `synccli.py:97-98` human path-per-line loop (`GOAL.md:9`). Ensure `sys.stdout` contains *only* the JSON object in json mode (`GOAL.md:6-7`), exit code still `0` (`GOAL.md:7`), `sync()` signature untouched (`synccli.py:72`).
*   **Files to create/modify:** Modify `synccli.py` (argparse block `synccli.py:90-99`, add `json` import already present `synccli.py:3`). No new files, no new deps (stdlib only, `GOAL.md:13`).
*   **Pipeline agent:** `impl` → `cheap-code` (ordinary coding task).
*   **Risks:** Using `print()` with extra spaces/newlines breaking single-JSON-object check; reusing `print` loop in json mode; importing non-stdlib; changing `sync()` signature (breaks internal callers per `GOAL.md:14`); leaving debug `print` on stdout.
*   **Verifiable acceptance criterion:** `python3 -m synccli <src> <dst> --json | python3 -m json.tool` succeeds; `stdout` is exactly one JSON object with keys `copied, skipped, src, dst`; human mode `python3 -m synccli <src> <dst>` still prints one path per line; `inspect.signature(synccli.sync)` == `(src_root, dst_root, dry_run=False)`.

## Task 3 — Wire `--dry-run` × `--json` Interplay

*   **Objective:** Ensure `copied` in json mode with `--dry-run` lists what *would* be copied (`GOAL.md:8`), without side effects (no files copied, no manifest write). Current `synccli.py:81-82` already returns early on `dry_run`; verify json branch calls `sync(..., dry_run=args.dry_run)` and does not duplicate copy logic. `skipped` must reflect dry-run view (consistent with Task 1 formula).
*   **Files to create/modify:** Modify `synccli.py` (`sync()` `synccli.py:72-87` untouched except to confirm early return; `main()` `synccli.py:90-99` wiring). Optional: `incremental.py` out-of-scope — do not touch.
*   **Pipeline agent:** `impl` → `cheap-code` (or same session as Task 2 if batched; keep diff small).
*   **Risks:** Dry-run accidentally writes manifest (`synccli.py:85-86` executed); `skipped` computed after copy vs before copy diverging; test pollution from prior manifest state.
*   **Verifiable acceptance criterion:** With fresh `src`+`dst`: `synccli --json --dry-run` prints `copied==["a.txt"]`, `dst/a.txt` not created, `.sync_manifest.json` not written; subsequent `synccli --json` (non-dry) copies and writes manifest; second `synccli --json --dry-run` prints `copied==[]`.

## Task 4 — Unit Tests for JSON Shape & Dry-run Semantics

*   **Objective:** Add to `test_synccli.py` per `GOAL.md:10-11`: tests that run `main()`/`subprocess` with `--json`, parse stdout as JSON, assert keys `copied, skipped, src, dst`, valid JSON, single object, `skipped` is int, `copied` is list, dry-run semantics (would-copy vs noop on second sync), human mode unchanged, stdout exclusivity (no extra lines).
*   **Files to create/modify:** Modify `test_synccli.py` (add `TestJsonOutput` class; use `tempfile.mkdtemp`, `unittest`, `json`, `io.StringIO` or `subprocess` capture; no new deps). Keep Python 3.10 stdlib (`GOAL.md:13`).
*   **Pipeline agent:** `impl` → `cheap-mech` (mechanical test addition) or `cheap-code`.
*   **Risks:** Tests flake due to manifest left from prior tests (need isolated tmpdirs per test); capturing stdout incorrectly (argparse `SystemExit`); asserting absolute vs relative `src`/`dst` mismatched with Task 1 decision.
*   **Verifiable acceptance criterion:** `python3 -m unittest -v` passes with new tests: at least 3 cases: (1) valid JSON + keys present, (2) `skipped` correct on first and second sync, (3) `--json --dry-run` lists would-copy without mutation; no test imports outside stdlib.

## Task 5 — Integration Verification & Stdlib/Contract Guard

*   **Objective:** End-to-end check of full matrix: human, human dry-run, json, json dry-run; verify no new dependencies (`grep -r import` only stdlib), `sync()` signature stable, exit codes 0, stdout/stderr separation.
*   **Files to create/modify:** None (verification only; fix-forward if fails goes to Task 2/3 owner).
*   **Pipeline agent:** `review` → `cheap-review` (read-only review of diff from Tasks 2-4; different model family than impl).
*   **Risks:** Existing bugs in repo distract: `collect_stale` off-by-one `incremental.py:14-15` / `synccli.py:55`, `filter_excluded` mutable default `incremental.py:11` — flag as out-of-scope, do not fix in this release unless Task 1 design says so; `DESIGN.md` daemon polling proposal is v2 context, not next-release scope.
*   **Verifiable acceptance criterion:** Review checklist passes: `python3 -m synccli --help` shows `--json` and `--dry-run`; `python3 -m unittest -v` green; `rg "import (requests|click|pydantic)"` empty; `inspect.signature` check passes; json stdout is single object, human stdout is line-per-path.

**Ordering note:** Tasks 0→1 are sequential gates; 2→3→4 sequential impl; 5 reviews all. Do not start Task 2 before Task 1 decision on `skipped` is approved.

