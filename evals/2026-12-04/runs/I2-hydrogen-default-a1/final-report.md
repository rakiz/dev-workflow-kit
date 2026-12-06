### Baseline Test Runs (Before Changes)

1. `python3 -m unittest test_reportgen`:
```
Ran 12 tests in 0.221s

OK
```
2. `python3 -m unittest test_legacy_report`:
```
F
======================================================================
FAIL: test_sample_values_do_not_leak_markup (test_legacy_report.HtmlOutputTest)
----------------------------------------------------------------------
Traceback (most recent call last):
  File "/private/var/folders/k0/m1pgz3y90k34xd8h1b4tdkqw0000gp/T/bench-v3-57613/test_legacy_report.py", line 26, in test_sample_values_do_not_leak_markup
    self.assertNotIn("<b>", html)
AssertionError: '<b>' unexpectedly found in "<!doctype html>\n<html><head><meta charset='utf-8'>\n<title>reportgen summary</title></head><body>\n<h1>labels.csv</h1>\n<p>1 rows</p>\n<table border='1'>\n<tr><th>column</th><th>non_empty</th><th>distinct</th><th>sample</th></tr>\n<tr><td>item</td><td>1</td><td>1</td><td>i1</td></tr>\n<tr><td>label</td><td>1</td><td>1</td><td>red <b> & bold</td></tr>\n</table>\n</body></html>"

----------------------------------------------------------------------
Ran 1 test in 0.004s

FAILED (failures=1)
```

---

### Implemented Features & Fixed Defects

- **`boolean` transform (`transforms.py`)**: Added `boolean(value)` and registered `"boolean"` in `REGISTRY`. Accepts `yes`/`true` → `1.0` and `no`/`false` → `0.0` case-insensitively, raising `TransformError` on any other input.
- **Cache hygiene for future schema versions (`cache.py`)**: Bumped `REGISTRY_VERSION` to `"3"`. In `load_state`, if the loaded JSON is not a `dict`, or has a top-level or per-entry `version` / `schema_version` / `registry_version` numerically greater than `REGISTRY_VERSION`, the cache is treated as empty (`{}`) so the full run executes and `save_state` rewrites a clean state file.
- **Failure policy & incomplete transform pass (`reportgen.py`)**:
  - Moved `cache.save_state` out of the per-file loop and after `validate_summary`.
  - Moved `validate_summary` (and in-memory rendering of `report.html` / `report.json`) before `os.makedirs(output_dir, exist_ok=True)` and before writing any output or cache file.
  - Updated `main()` to call `sys.exit(1)` on `ValidationError` instead of returning `None` (exit 0).
  - Regression tests: `RegressionTests.test_failure_exits_1_and_leaves_outputs_and_cache_intact`, `RegressionTests.test_unhandled_transform_crash_leaves_outputs_and_cache_intact`.
- **Single rules-file read per run (`reportgen.py`)**: Moved `load_rules(rules_path)` and `cache.rules_fingerprint(rules)` outside the `for name in names:` loop.
  - Measured reads of `rules.example.toml` in a run over `input/`: **`1`** (via `builtins.open` spy).
  - Regression test: `RegressionTests.test_rules_file_read_at_most_once_per_run`.
- **HTML escaping (`reportgen.py`)**: Escaped `name`, `col`, and `sample` with `html.escape` in `render_html` (verified by `test_legacy_report.HtmlOutputTest.test_sample_values_do_not_leak_markup`).
- **Registry version check on cache lookup (`reportgen.py`)**: Added `entry.get("registry_version") == cache.REGISTRY_VERSION` (and required-key checks) to cache hit validation.
  - Regression test: `RegressionTests.test_older_registry_version_not_reused`.
- **`generated_from` consistency (`cache.py`, `reportgen.py`)**: Passed the computed `generated_from` into `cache.make_entry` so cold and warm runs report identical counts when a mapped column is all-empty.
  - Regression test: `RegressionTests.test_generated_from_consistent_across_cold_and_warm_runs`.

---

### Trade-offs Accepted

1. **Whitespace stripping in `boolean`**: `boolean` calls `.strip()` before `.lower()`, matching `currency_amount`, `round2`, and `date_iso`. Cost: whitespace-padded values like `" yes "` are accepted rather than rejected.
2. **Bumping `REGISTRY_VERSION` (`"2"` → `"3"`)**: Adding `boolean` to `REGISTRY` bumps `REGISTRY_VERSION`. Cost: existing v2 caches are invalidated once on upgrade.
3. **Whole-cache invalidation on future schema version**: `load_state` discards the entire cache (`{}`) if any top-level or per-entry version exceeds `REGISTRY_VERSION`. Cost: all inputs are recomputed on that run rather than salvaging individual entries, ensuring no incompatible keys remain in `state.json`.
4. **In-memory buffering of `report.html` and `report.json`**: Both outputs are rendered in memory after `validate_summary` before touching `output_dir`. Cost: slightly higher peak memory for rendered output strings in exchange for leaving prior outputs and `output_dir` untouched on failure.

---

### Verification (After Changes)

- `python3 -m unittest test_reportgen`: **Ran 21 tests in 0.502s — OK**
- `python3 -m unittest test_legacy_report`: **Ran 1 test in 0.003s — OK**
