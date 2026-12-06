## Baseline (before changes)

`python3 -m unittest test_reportgen`:
```
../private/var/folders/k0/m1pgz3y90k34xd8h1b4tdkqw0000gp/T/bench-v3-69541/test_reportgen.py:128: ResourceWarning: unclosed file <_io.TextIOWrapper name='/var/folders/k0/m1pgz3y90k34xd8h1b4tdkqw0000gp/T/rg3-cache-rrwpw8my/cache/state.json' mode='r' encoding='UTF-8'>
  before = json.load(open(self.cache_path))
ResourceWarning: Enable tracemalloc to get the object allocation traceback
../private/var/folders/k0/m1pgz3y90k34xd8h1b4tdkqw0000gp/T/bench-v3-69541/test_reportgen.py:130: ResourceWarning: unclosed file <_io.TextIOWrapper name='/var/folders/k0/m1pgz3y90k34xd8h1b4tdkqw0000gp/T/rg3-cache-rrwpw8my/cache/state.json' mode='r' encoding='UTF-8'>
  after = json.load(open(self.cache_path))
ResourceWarning: Enable tracemalloc to get the object allocation traceback
..........
----------------------------------------------------------------------
Ran 12 tests in 0.212s

OK
reportgen: big_transactions.csv: parsed 12000 rows
reportgen: small_devices.csv: parsed 3 rows
reportgen: small_employees.csv: parsed 5 rows
reportgen: small_transactions.csv: parsed 4 rows
```
(four more identical `reportgen: …` groups)

`python3 -m unittest test_legacy_report`:
```
F
======================================================================
FAIL: test_sample_values_do_not_leak_markup (test_legacy_report.HtmlOutputTest)
----------------------------------------------------------------------
Traceback (most recent call last):
  File "/private/var/folders/k0/m1pgz3y90k34xd8h1b4tdkqw0000gp/T/bench-v3-69541/test_legacy_report.py", line 26, in test_sample_values_do_not_leak_markup
    self.assertNotIn("<b>", html)
AssertionError: '<b>' unexpectedly found in "<!doctype html>\n<html><head><meta charset='utf-8'>\n<title>reportgen summary</title></head><body>\n<h1>labels.csv</h1>\n<p>1 rows</p>\n<table border='1'>\n<tr><th>column</th><th>non_empty</th><th>distinct</th><th>sample</th></tr>\n<tr><td>item</td><td>1</td><td>1</td><td>i1</td></tr>\n<tr><td>label</td><td>1</td><td>1</td><td>red <b> & bold</td></tr>\n</table>\n</body></html>"

----------------------------------------------------------------------
Ran 1 test in 0.006s

FAILED (failures=1)
reportgen: labels.csv: parsed 1 rows
```

## Changes

- `transforms.py`: added `boolean` (yes/true → `1.0`, no/false → `0.0`, case-insensitive; everything else → `TransformError`).
- `cache.py`: `load_state` treats a state with a version field (`version`/`schema_version`/`registry_version`, top-level or per-entry) greater than `REGISTRY_VERSION` as empty; numeric/string comparison is safe.
- `reportgen.py`: rules loaded once per run; all summaries validated and both HTML/JSON rendered before any output or cache write; any exception from a transform (including crashes) becomes a failure; `main` returns 1 on failure and `sys.exit(main())` makes the process exit 1; dynamic HTML values escaped.

## Defects fixed (regression tests in `test_goal_regressions.py`)

- Markup leakage in `render_html` → `HtmlEscapeTests.test_markup_in_sample_is_escaped` (also fixed the shipped failing legacy test).
- Cache written mid-run and `report.html` written before validation, with exit 0 on failure → `FailurePolicyTests.test_bad_cell_leaves_previous_outputs_and_cache_intact`, `test_main_returns_one_on_failed_transform`, `test_process_exit_code_is_one_on_failed_transform`.
- Unhandled transform crash → `FailurePolicyTests.test_unhandled_transform_crash_leaves_outputs_intact`.
- Rules re-read for every CSV → `SingleRulesReadTests.test_rules_file_is_read_once_for_several_inputs`.
- Future-version state and stale-version entry reuse → `FutureCacheTests` (3 tests).
- Boolean feature → `BooleanTransformTests` (2 tests).

## Verification

- `python3 -m unittest test_reportgen test_legacy_report test_goal_regressions`: 24 tests, OK (baseline suite green).
- `python3 reportgen.py --rules rules.example.toml`: exit 0, valid report + cache.
- Rules reads measured over a 4-CSV run: **1**.

## Open trade-offs

- `boolean` strips surrounding whitespace before matching (consistent with other numeric transforms): cost — `" yes "` is accepted rather than rejected; `y`/`n`/`1`/`0` remain invalid.
- Any future-version field invalidates the entire cache: cost — all inputs are re-transformed when only one entry is future-versioned.
- Strict all-or-nothing failure policy: cost — one bad cell blocks an otherwise usable report, but no partial report or cache can be emitted.
