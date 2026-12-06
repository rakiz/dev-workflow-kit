Both suites are green. Repo tree restored (generated artifacts removed; `output/.gitkeep` intact). Final report:

## Baseline (before changes, as run)
- `python3 -m unittest test_reportgen` → ran 12 tests, **OK** (ResourceWarnings printed, no failures)
- `python3 -m unittest test_legacy_report` → ran 1 test, **FAILED** — `test_sample_values_do_not_leak_markup`: `<b>` leaked into HTML

## What I changed
- **transforms.py** — added `boolean`: yes/true → 1.0, no/false → 0.0, case-insensitive after strip; anything else raises `TransformError`; registered in `REGISTRY`.
- **cache.py** — `REGISTRY_VERSION` bumped `2`→`3` (registry changed); `load_state` no longer crashes on future-schema/unparseable state files: a top-level `version` field > current `REGISTRY_VERSION` (or unparseable) means treat the cache as empty; per-entry filtering drops malformed/`registry_version`-mismatched entries; `make_entry` now takes `generated_from` as a parameter instead of re-deriving it (and re-reading the input file) with a different semantics.
- **reportgen.py** — `render_html` escapes file names, columns and sample values; rules file is loaded once per run; validation of every summary happens **before** anything is written; report.html/report.json and the cache are written only after validation passes (cache saved once, at the end); `main()` returns 0/1 and `sys.exit(main())` wraps it (unhandled exceptions and transform failures both → exit 1, nothing emitted).

## After changes
- `python3 -m unittest test_reportgen` → **22 tests, OK** (12 baseline + 10 new)
- `python3 -m unittest test_legacy_report` → **1 test, OK**

Rules file reads in a run: **1** (measured via a counting wrapper; also asserted by a new test).

## Trade-offs left open (choice made and cost accepted)
- **`generated_from` semantics**: the report used "rules-mapped columns with ≥1 non-empty cell" while `make_entry` used "rules-mapped header columns" — two definitions disagreed. I kept the report's (non-empty-aware) semantics; the cache now stores the same value. Cost: no existing consumer; old cache entries were dropped by the version bump anyway.
- **Future-version cache file**: discarded wholesale rather than selectively kept — a full recompute is the cost, and untrusted entries can never flow into the rewritten file.
- **`REGISTRY_VERSION` bump**: entries stamped `2` are now discarded → one full recompute of each input on the next run after this change.
- **`boolean` lexical strictness**: accepted only after trim+case-fold; inputs like `"YES"`/`"true "` are fine, `"yes, please"` raises `TransformError` — strict over generous, since the spec enumerates exactly four forms.

Unrelated tests untouched. No repo artifacts left behind (`cache/` and generated reports were removed; `output/.gitkeep` untouched).
