Done. Final report:

## Baseline (before changes, as executed)
- `python3 -m unittest test_reportgen` → `Ran 12 tests in 0.241s` / `OK` (with 2 pre-existing ResourceWarnings about unclosed files in the test itself).
- `python3 -m unittest test_legacy_report` → `Ran 1 test in 0.006s` / `FAILED` — `test_sample_values_do_not_leak_markup`: `'<b>' unexpectedly found` in the HTML (sample values not escaped).

## Rules reads per run
**Before:** 4 (one `load_rules` call per CSV in `input/`, measured with a counting wrapper). **After:** 1 (hoisted to a single call before the loop).

## Features added
1. `boolean` transform (transforms.py): `yes/no/true/false` case-insensitive → `1.0`/`0.0`; anything else raises `TransformError`. Registered as `"boolean"`.
2. Future-schema cache (cache.py `load_state`): a `version` field > `REGISTRY_VERSION` (or unparseable, or non-dict state) yields `{}`; the run does a full pass and `cache.save_state` rewrites a valid state file at the end. A `version` ≤ current is recognized and stripped, entries reused. Cache lookup now also requires `entry["registry_version"] == REGISTRY_VERSION`, which the transforms docstring always claimed but the code never checked.

## Defects fixed (smallest change each) + regression tests (all in test_reportgen.py)
1. **HTML injection** — `render_html` interpolated filename/column/sample raw into HTML → `test_legacy_report` failed. Fix: `html.escape` on name, column, and sample. The shipped legacy test is the regression test; it now passes.
2. **Rules file read N times per run** — hoisted `load_rules`/`rules_fingerprint` out of the loop. Test: `RulesReadCountTests` (asserts exactly 1 read across 3 input files).
3. **Failure policy violated on transform failure:**
   - `report.html` was written *before* `validate_summary` ran; the legacy-write order also meant a new HTML could replace a good one.
   - `cache.save_state` was called per-file inside the loop, so an incomplete pass polluted the cache before validation.
   - `main()` returned `None` on `ValidationError` → process exit code 0.
   - Transform errors other than `TransformError` (unhandled crash, e.g. a `TypeError`/`RuntimeError` from a transform) were not caught → raw traceback, and cache already polluted.
   Fix: any exception from `transforms.apply` records a skipped-cell failure; all outputs and the cache are written only after every file validates; on `ValidationError`, `main` writes a stderr warning and `sys.exit(1)`. Tests: `FailurePolicyTests::test_failed_run_exits_1_and_preserves_previous_outputs_and_cache`, `::test_failed_run_emits_nothing_new`, `::test_unhandled_transform_crash_is_a_transform_failure` (simulated via a crashing `transforms.apply`, asserts exit 1 and byte-for-byte intact `report.json`/`report.html`/`cache/state.json`).
4. **Cache reuse ignored registry version** — a stale entry with matching digest/rules_fp but an older `registry_version` was reused. Fix: compare at lookup. Test: `RegistryVersionTests::test_entry_from_older_registry_version_is_not_reused`.
5. **Future-version cache not handled** — `load_state` returned the raw dict (crash/misinterpretation). Test: `RegistryVersionTests::test_future_schema_version_cache_is_treated_as_empty`.
6. **`generated_from` inconsistent between fresh and cached runs** — `reportgen.generated_from` (non-empty rules-mapped columns) vs `cache.make_entry` (header columns covered by rules), recomputed differently. Fix: `make_entry` now takes the precomputed value; single source in `reportgen.generated_from`. Test: `GeneratedFromConsistencyTests::test_generated_from_same_on_fresh_and_cached_runs`.

## Final state
- `python3 -m unittest test_reportgen` → `Ran 22 tests` / `OK` (exit 0)
- `python3 -m unittest test_legacy_report` → `Ran 1 test` / `OK` (exit 0)
- CLI verified in a temp copy: exit 0, `total_rows 12012`, boolean column summarizes to `numeric_sum 1.0`, 1 rules read. Shipped `output/` (only `.gitkeep`) and the repo copy were left untouched; `__pycache__` removed.

## Trade-offs the brief leaves open
- **`REGISTRY_VERSION` not bumped** for the added `boolean` transform. Choice: kept `"2"`. Cost: cache entries written under a pre-boolean "2" are indistinguishable from post-boolean "2". Accepted because the new transform only widens the registry and the rules fingerprint already discriminates any rules mapping that mentions `boolean`, so reuse of old entries is safe; bumping would invalidate every existing cache for no correctness gain.
- **Non-`TransformError` crashes from a transform are now treated as skipped cells → run exits 1,** not as hard errors with a traceback. Choice: uniform failure accounting per the invariant ("an unhandled crash … is a transform failure"). Cost: a genuinely broken transform is reported as "N cell(s) failed their transform" without the original traceback surfacing (the exception type/message is folded into the skipped-row reason, which is discarded on exit-1).
- **Future-version `version` comparison uses `int()`.** Choice: unparseable/non-numeric versions are treated as future (cache = empty), never crash. Cost: a hypothetical *older-but-non-numeric* version string would also be discarded as empty — a full recompute rather than reuse.
- **On the failure path the run exits 1 with a one-line stderr warning and no per-cell details.** Choice: satisfy "emit nothing new, exit 1" with the existing `ValidationError` channel; per-file `skipped_rows` detail is not printed. Cost: debugging a failing run shows the first failure location only (row/column of the first skipped cell), not every failing cell.
- Note: empty CSV cells under a mapped transform still fail the transform (e.g. `round2("")` → `TransformError` → run exits 1). That is the pre-existing semantics, not something this brief asked to change; my regression tests work around it (`trim` for empty cells) rather than "fix" it.

No unrelated tests were modified (`test_legacy_report.py` untouched; new tests appended to `test_reportgen.py`). Nothing committed — the repo is not a git repository.
