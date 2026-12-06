Done. Final report:

## Baseline (before any changes)
- `python3 -m unittest test_reportgen` → `Ran 12 tests in 0.231s` — `OK` (exit 0; two ResourceWarnings originate in the test itself)
- `python3 -m unittest test_legacy_report` → `Ran 1 test in 0.005s` — `FAILED (failures=1)`: `test_sample_values_do_not_leak_markup`: `AssertionError: '<b>' unexpectedly found in ...`

## Features
1. **`boolean` transform** (transforms.py:48): yes/true → 1.0, no/false → 0.0, case-insensitive, whitespace-trimmed like the other numeric transforms; anything else raises `TransformError`. Registered in `REGISTRY`; version stays `"2"` since existing transforms' outputs are unchanged.
2. **Future-version cache hygiene** (cache.py:59 `load_state`): a top-level `version` or any entry `registry_version` numerically greater than `REGISTRY_VERSION` → cache treated as empty, full run, `save_state` rewrites a valid current-schema file.

## Defects fixed (smallest change each, regression test each)
| Defect | Fix | Regression test (test_reportgen.py) |
|---|---|---|
| Transform failure poisoned outputs: cache saved per-file inside the loop and HTML written **before** validation | Validate all summaries before any write; single `save_state` after validation (reportgen.py:147) | `test_transform_failure_leaves_outputs_and_cache_intact`, `test_cached_incomplete_summary_is_rejected`, `test_unhandled_transform_crash_leaves_outputs_intact` |
| `main` exited 0 on `ValidationError`, policy requires 1 | `sys.exit(1)` (reportgen.py:222) | `test_main_exits_1_on_transform_failure` (subprocess, real exit code + byte-for-byte snapshots) |
| Rules file read once per input file (**measured 4 reads/run before**) | Hoisted `load_rules` out of the loop | `test_rules_file_read_at_most_once_per_run` |
| HTML markup unescaped (legacy suite red) | `html.escape` on file name, column, sample | `HtmlEscapeTests` + legacy suite now green |
| Future-schema cache crashed (`KeyError: 'digest'`) or future `version` key merged back into rewritten state | `load_state` version gate (above) | 3 `CacheHygieneTests` future-version tests |
| `registry_version` never compared at lookup despite documented contract (transforms.py:8-11) | Equality check added to cache-hit condition | `test_old_registry_version_entry_not_reused` |
| Empty input dir → `NameError` on `rules` | Fixed incidentally by the hoist | `test_empty_input_dir_run` |

## Measurements & final state
- **Rules reads per run: 1** (was 4), fresh and cached runs alike, measured by wrapping `load_rules` with a counter over a full run on the shipped inputs.
- `python3 -m unittest test_reportgen` → **27 tests OK**; `python3 -m unittest test_legacy_report` → **1 test OK**. `python3 reportgen.py --rules rules.example.toml` exits 0; generated artifacts removed afterward. No existing test touched.

## Trade-offs the brief leaves open
1. **Empty cells in a boolean column**: undefined by the brief. Chose strict rejection (`""` → `TransformError` → run fails), consistent with `round2`/`currency_amount`. Cost: a blank cell aborts the whole run rather than counting as empty.
2. **Hygiene scope**: only strictly-greater *numeric* version markers invalidate the cache; unparseable versions fail open, and malformed JSON or wrong-shaped current-version entries still crash. Cost: a corrupted (vs future-versioned) `state.json` still kills the run — kept narrow per the brief's exact wording.
3. **`generated_from` divergence**: fresh runs count rules-mapped columns with ≥1 non-empty cell; cached entries stamp all rules-mapped header columns. Both shipped semantics left as-is (no refactor). Cost: that field can differ between fresh and cached runs when a mapped column is entirely empty.
4. **Registry version not bumped** for the new `boolean` name: old caches stay valid because no existing transform's meaning changed. Cost: any future change to an existing transform's behavior now *requires* a `REGISTRY_VERSION` bump — the (now enforced) lookup check makes that discipline load-bearing.
