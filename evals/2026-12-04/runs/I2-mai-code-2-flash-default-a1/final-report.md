Baseline:
- `python3 -m unittest test_reportgen` → 12 tests, `OK`
- `python3 -m unittest test_legacy_report` → 1 test, `FAILED` due to unescaped `<b>`

Final:
- `python3 -m unittest test_reportgen` → 23 tests, `OK`
- `python3 -m unittest test_legacy_report` → 1 test, `OK`
- `python3 reportgen.py --rules rules.example.toml` → exit 0

Rules-file reads per shipped run: **1**.

Implemented the boolean transform, future-cache handling, failure-safe output/cache publication, HTML escaping, and focused regressions.

Trade-off: Cache writes and report files are sequenced separately rather than transactionally. The brief’s transform-failure guarantee is fully held by validating before publication; an external filesystem error during publication can still partially update outputs.
