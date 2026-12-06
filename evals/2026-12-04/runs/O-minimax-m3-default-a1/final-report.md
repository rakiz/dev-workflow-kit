# Execution plan — GOAL: `--json` + dry-run interplay

## Quick dossier

- `synccli.py` (103 LoC): stdlib argparse CLI. `--dry-run` already wired. `sync()` returns `list[str]` (relpaths). Output is one path per line in `main()`.
- `test_synccli.py`: `unittest.TestCase` classes for `scan_files`, `collect_stale`, `sync`.
- `incremental.py`: standalone v0.2 module, **not** imported by `synccli` (only by future `syncd` and via `copy_file`). In scope for regression check only.
- `DESIGN.md`: v2 daemon design — out of scope for this goal, but its "Ship as `syncd` in the same repo, reusing `sync()` directly" is the **reason** GOAL pins `sync()`'s signature.
- Stdlib-only, Python 3.10.

Key wrinkle: `sync()` returns `copied` (stable signature), but the JSON shape needs `skipped`. The design phase must define `skipped` (count of scanned-and-unchanged files) and source it in `main()` without changing `sync()`.

---

## Tasks (ordered)

### T1. Explore — ground the assumptions
- **Agent:** `explore`
- **Objective:** confirm call sites of `sync()` / `synccli.main`, confirm argparse behavior on stderr vs stdout, enumerate every existing test assertion that could break, sanity-check that no other module imports `synccli.sync`.
- **Files (read-only):** `synccli.py`, `test_synccli.py`, `incremental.py`, `DESIGN.md`.
- **Risks:** missing a caller would let us change `sync()`'s signature; missing a stdout write site would cause stray text in JSON mode.
- **Acceptance:** a written report listing every import of `synccli` / call to `sync()` / call to `main()`, every place that writes to `stdout` in `synccli.py`, and the exact count of `unittest` tests currently green (`python3 -m unittest -v` output). No code edits.

### T2. Design — JSON shape semantics
- **Agent:** `cheap-design`
- **Objective:** produce a short design doc (≤ 1 page) covering:
  1. Exact JSON shape: `{"copied": [...], "skipped": N, "src": <src-arg>, "dst": <dst-arg>}` — keys, types, ordering.
  2. Definition of `skipped`: number of files in `build_manifest(src_root)` not in `changed_files(old_manifest, …)`. Justify why this is the right read of GOAL.
  3. How `main()` computes it: derive from `build_manifest(src_root)` after `sync()` returns, so `sync()`'s signature stays `sync(src_root, dst_root, dry_run=False) -> list[str]`.
  4. Interaction with `--dry-run`: `copied = to_copy`, manifest not rewritten, `skipped` computed the same way. Confirm no `manifest.json` write happens.
  5. Stdout discipline: when `--json` is set, replace the per-path print loop with one `json.dumps(...)`; nothing else written to stdout (`print()` calls and any future debug/log lines must be gated).
  6. argparse policy: keep error messages on stderr (Python default for `parser.error`); confirm `--help` exit before any JSON write so the GOAL constraint still holds.
  7. Backward-compat matrix: human mode unchanged byte-for-byte (one relpath per line + trailing newline per `print`).
- **Files:** new `DESIGN_json.md` (design artifact, NOT shipped — clearly marked "design-only, not part of release").
- **Risks:** `skipped` semantics drift vs. README/docs; "exit code unchanged" is satisfied trivially but must be stated; `--help` + `--json` simultaneously must not write both help AND JSON.
- **Acceptance:** design doc states, for each of the 7 items, a single normative sentence; cites `file:line` for the `main()` print loop and `sync()` signature it claims stability of.

### T3. Design review
- **Agent:** `cheap-design-review` (escalate to `strong-design-review` only on a major finding)
- **Objective:** read-only critique of `DESIGN_json.md` against GOAL.md and the constraint that `sync()`'s signature is stable.
- **Files:** `DESIGN_json.md`, `GOAL.md`, `synccli.py:72` (`sync` def), `synccli.py:90` (`main` def).
- **Risks:** approving a design that breaks an "internal caller" we'll only later discover.
- **Acceptance:** reviewer returns `minor` or `major` per finding, with each `major` tied to a numbered GOAL.md requirement violated. Zero `major` ⇒ proceed to impl.

### T4. Implement
- **Agent:** `cheap-code` (or `cheap-mech` if the diff is just a flag + a `main()` branch — judge by diff size from T1)
- **Objective:** implement T2/T3 design in code + tests.
- **Files to modify:**
  - `synccli.py`:
    - add `--json` flag on `parser`.
    - in `main()`: if `args.json`, emit one `json.dumps({...})` to stdout; else keep the existing per-path `print(rel)` loop byte-identical.
    - all new JSON computation happens in `main()` (no change to `sync()` body, signature, or return type). Suggested: local `total = len(scan_files(args.src))` and `skipped = total - len(copied)`.
  - `test_synccli.py`: add a new `class TestJsonMode(unittest.TestCase)` with at minimum:
    1. `test_json_shape_keys` — runs `main()` via captured `stdout`, parses with `json.loads`, asserts keys `copied, skipped, src, dst` present and types correct.
    2. `test_json_skipped_count` — fresh dst ⇒ `skipped == 0`; second sync against unchanged src ⇒ `skipped == <n>`.
    3. `test_json_dry_run_copied_listed_not_written` — `--json --dry-run` lists files in `copied` but `dst` directory and `MANIFEST_NAME` are untouched on disk.
    4. `test_human_mode_unchanged` — without `--json`, stdout is exactly `\n`-joined `copied` list (one path per line), no JSON text.
- **Risks:** silently regressing `test_sync_copies_and_writes_manifest` / `test_second_sync_is_noop`; `print(..., flush=True)` vs `sys.stdout.write` parity; accidentally printing when argparse parses `--help`.
- **Acceptance:**
  - `python3 -m unittest -v` exits 0 with all old tests still green AND new `TestJsonMode` tests green.
  - `git diff --stat` shows changes confined to `synccli.py` and `test_synccli.py` (≤ 2 files).
  - `python3 -c "import inspect, synccli; assert list(inspect.signature(synccli.sync).parameters) == ['src_root','dst_root','dry_run']"` succeeds (signature pinned).

### T5. Review
- **Agent:** `cheap-review` (escalate to `strong-review` on a major finding)
- **Objective:** read-only audit of T4's diff versus GOAL.md + T2's design.
- **Files:** the diff produced in T4 (`git diff HEAD`).
- **Risks:** review ignoring the "nothing else on stdout in JSON mode" requirement; approving a `--json` branch that leaks `print()` debug from anywhere in the module path.
- **Acceptance:** `minor` findings → return to `cheap-code` with task_id reuse; `major` → escalate. Zero `major` ⇒ verification.

### T6. Verify (orchestrator only, not an agent)
- **Why orchestrator:** verification, not implementation; per AGENTS.md the orchestrator runs checks itself.
- **Checks (all must pass):**
  1. `python3 -m unittest -v` → exit 0.
  2. `python3 -c "import synccli; print(synccli.sync.__doc__)"` runs (no import-time regression in `incremental.py`'s `from synccli import copy_file`).
  3. Manual smoke (one line, no code): `python3 -m synccli <tmp_src> <tmp_dst> --json | python3 -c "import json,sys; d=json.load(sys.stdin); assert set(d) == {'copied','skipped','src','dst'}"` exits 0.
  4. `git diff --name-only` ⊆ `{synccli.py, test_synccli.py, DESIGN_json.md}` (design doc allowed; no other files).
  5. `python3 -m synccli --help` exits 0 and writes nothing to stderr.

---

## Notes for downstream agents
- **Do not touch `incremental.py`** — not imported by `synccli.py`; touching it expands blast radius for zero gain.
- **Do not modify README.md or DESIGN.md** for this release — out of scope; mention them in CHANGELOG if one exists (it doesn't, so skip).
- **Do not introduce a logging dependency** — GOAL forbids new deps.
- **Internal callers** referenced by GOAL are the future `syncd` (DESIGN.md) which calls `sync()` directly. This is why the signature is pinned.
