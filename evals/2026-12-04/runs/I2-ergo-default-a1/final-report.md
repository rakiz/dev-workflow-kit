Implemented in this repo copy only, without subagents.

### Baseline before changes

- `python3 -m unittest test_reportgen`
  - `Ran 12 tests in 0.220s`
  - `OK`
  - Also emitted `ResourceWarning: unclosed file` from `test_reportgen.py:128` and `:130`.
- `python3 -m unittest test_legacy_report`
  - `Ran 1 test in 0.004s`
  - `FAILED (failures=1)`
  - `test_sample_values_do_not_leak_markup`: `'<b>' unexpectedly found` in `report.html`.

### Changes

- Added `boolean` transform: case-insensitive `yes`/`true` → `1.0`, `no`/`false` → `0.0`; anything else raises `TransformError`.
- Cache hygiene: current cache schema has no top-level version, so future detection checks `registry_version` on entries, plus possible top-level `version`, `schema_version`, `registry_version`, and nested `entries`/`files`. Numeric/dotted versions are compared numerically; future or unparseable versions make the cache load as `{}`.
- Fixed invariant violations:
  - Cache writes happened per file before validation; a failed transform could leave cache entries. Now cache writes happen only after a fully successful run.
  - `report.html` was written before validation. Validation now happens before writing either report.
  - CLI failures returned exit code 0 because `main()` returned `None`. It now exits 1 on transform validation failure.
  - Cached summaries with `skipped_rows` were reused without validation. They are now rejected and recomputed.
  - Cache entries did not check `registry_version` on lookup. They now require the current registry version.
- Fixed a `generated_from` inconsistency: fresh reports used “mapped columns with non-empty data” while cached entries used “mapped header columns”; cached `small_devices.csv` reports changed from 1 to 2. New entries now store the report-consistent value, and reused old entries are recomputed.
- Fixed the legacy suite’s markup leak by escaping file names, column names, and sample values in HTML.
- Rules are loaded once per run instead of once per CSV.

### Verification

- `python3 -m unittest test_reportgen`: `Ran 23 tests ... OK`.
- `python3 -m unittest test_legacy_report`: `Ran 1 test ... OK`.
- `python3 reportgen.py --rules rules.example.toml`: completed with 12,012 rows, expected four files, `small_transactions.csv` amount `numeric_sum` 275.59.
- Rules-read measurement, wrapping `reportgen.load_rules` during a run with two CSVs: **1 call**.

### Trade-offs

- Future-version handling is conservative: an unparseable version is treated as future. Cost: such a cache is discarded and recomputed rather than risking reuse.
- Cache updates are now all-or-nothing at the end of a successful run. Cost: a failed run does not retain cache progress for files that did transform successfully; this is intentional to preserve the previous cache byte-for-byte.
- No unrelated refactors; `test_legacy_report.py` was left untouched.
