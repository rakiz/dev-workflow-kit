**Baseline (before changes)**

`python3 -m unittest test_reportgen` — exit 0, `Ran 12 tests in 0.221s` / `OK` (ResourceWarnings on unclosed cache files).

`python3 -m unittest test_legacy_report` — exit 1, `Ran 1 test` / `FAILED`: `test_sample_values_do_not_leak_markup` found raw `<b>` in HTML.

**Done**

- `boolean` transform: yes/true → 1.0, no/false → 0.0 (case-insensitive); anything else raises `TransformError`.
- Future `cache/state.json` (`version` > `REGISTRY_VERSION`) is treated as empty and rewritten.
- Rules file is read **once** per run (`RULES_READS 1`).
- Transform failure exits 1 and leaves prior `report.json`, `report.html`, and cache byte-for-byte.

**Defects fixed** (regression tests in `test_reportgen.py`; HTML case already in `test_legacy_report.py`)

1. HTML samples/names were not escaped.
2. Failed transforms were cached mid-run and only warned; HTML was written before validation.
3. A future schema version crashed `load_state` / cache reuse.

**Trade-off:** a future schema is detected only by a numeric top-level `version` greater than `REGISTRY_VERSION`. A future file with no such field is loaded as today's per-file map and can still crash. That matches the brief's stated field; rejecting every unrecognized shape would drop caches this version still writes.
