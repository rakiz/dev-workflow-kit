Implemented boolean transforms, future-cache invalidation, single rules read, transactional transform failures, exit 1 behavior, and HTML escaping.

Baseline before changes:
- `python3 -m unittest test_reportgen` → 12 tests, OK
- `python3 -m unittest test_legacy_report` → 1 failure: unescaped HTML markup

Final:
- `test_reportgen` → 18 tests, OK
- `test_legacy_report` → 1 test, OK
- Rules reads per full run: 1

Trade-off: cache replacement remains per completed successful run, not multi-file atomic with report writes; this minimizes scope/cost while guaranteeing byte preservation for every transform failure specified by the brief.
