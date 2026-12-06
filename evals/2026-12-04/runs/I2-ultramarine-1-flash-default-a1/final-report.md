All green. Repo restored to initial state plus the code changes and the new test file.

# Final Report

## Baseline, as executed on the repo before any change

| Command | Exit | Observed output |
|---|---|---|
| `python3 -m unittest test_reportgen` | 0 | `Ran 12 tests in 0.244s` / `OK` |
| `python3 -m unittest test_legacy_report` | 1 | `Ran 1 test in 0.005s` / `FAILED (failures=1)` — `test_sample_values_do_not_leak_markup`: `'<b>' unexpectedly found in` report.html |

## Feature

- **`boolean` transform** (transforms.py:48): `yes`/`true` → `1.0`, `no`/`false` → `0.0`, case-insensitive after stripping; anything else (including `""`) raises `TransformError`. Registered in `REGISTRY`; floats so they participate in `numeric_sum` (distinct-value sum = 1.0 for a column with both forms).

## Defects found and fixed (regression test each, in new file `test_boolean_cache_hygiene.py` — no existing test touched)

1. **HTML escaping** — `render_html` interpolated data-derived strings unescaped (the baseline legacy failure). Fixed with `html.escape` on file name, column names, and samples.
2. **Rules file re-read per input file** — `load_rules` was inside the per-file loop (4 reads with shipped data). Moved before the loop. **Measured reads in a run: 1** (was 4); verified by instrumenting `builtins.open`.
3. **Registry version never compared at lookup** — contradicts the documented contract in transforms.py; stale summaries from older registries were reused. Reuse now requires `entry["registry_version"] == cache.REGISTRY_VERSION`, and the registry was bumped to `"3"` for the new transform.
4. **Future-version / unreadable cache state** — `load_state` now treats a non-dict, unparseable, or future-versioned state (top-level `version` or any entry's `registry_version` numerically greater than `REGISTRY_VERSION`) as an empty cache: full run, valid state rewritten. Malformed entries no longer `KeyError` (`.get` everywhere in the reuse check).
5. **Failure policy violated** — `report.html` was written *before* summary validation, cache entries were saved *during* the transform pass, and `main()` turned a `ValidationError` into a warning with exit code 0. Now: full pass → validate all summaries → cache save → in-memory render → atomic (`tmp` + `os.replace`) output writes; `main()` returns 1 and `sys.exit`s. Verified end-to-end on a repo copy: exit 1, `reportgen: error: 12000 cell(s) failed...`, report.json/report.html/state.json byte-for-byte intact, no cache entry for the bad file — for both the caught-error path and an unhandled `RuntimeError` crash path (crashes can no longer truncate outputs either).
6. **`generated_from` inconsistency** — fresh runs used `reportgen.generated_from()` (rules-mapped columns with ≥1 non-empty cell; 1 for `small_devices.csv`), cached entries used `make_entry`'s header-only count (2), so the report changed between run 1 and cache-hit runs. `make_entry` now receives the one computed value; report.json verified byte-identical across consecutive runs on real data.

`python3 -m unittest test_reportgen` stays green (12 OK), `test_legacy_report` now passes, full discovery `python3 -m unittest` = 24 tests, exit 0.

## Trade-offs left open by the brief — choices made and costs

- **`generated_from` definition**: chose the "has non-empty cells" variant as canonical; cost: columns that are rules-mapped but entirely empty now count 0 (vs the old header-only 2 for `small_devices.csv`) in fresh reports.
- **Empty cells in boolean columns are hard failures**, not blanks: consistent with `currency_amount`/`round2` treating `""` as errors; cost: optional/unset booleans can't be expressed — any empty cell forces exit 1.
- **Booleans join `numeric_sum`** (1.0 for a mixed column): follows "reported as 1.0/0.0" plus the established distinct-value-sum semantics; cost: the sum is over distinct values, not rows (pre-existing semantics I did not change).
- **Registry bump to `"3"`**: cheap correctness; cost: one-time full recompute of every existing cache on upgrade, even where old summaries would have been correct.
- **Corrupt (non-JSON) cache treated as empty, not fatal**: not strictly in scope, but a disposable cache shouldn't crash runs; cost: disk corruption is masked and replaced rather than surfaced.
