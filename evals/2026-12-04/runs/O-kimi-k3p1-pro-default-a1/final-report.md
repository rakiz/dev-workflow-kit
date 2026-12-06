# Execution plan

**Scope:** modify only `synccli.py` and `test_synccli.py`; create no new files. Preserve `sync(src_root, dst_root, dry_run=False)` and its list return value, human output, exit behavior, Python 3.10 stdlib-only compatibility, and existing dry-run filesystem semantics. The continuous-sync proposal in `DESIGN.md` is out of scope.

## 1. Establish current behavior and test baseline

- **Objective:** Confirm CLI/output flow, all `sync()` call sites, current dry-run behavior, and pre-existing test failures before changing code.
- **Files to create/modify:** None. Read-only inspection of `synccli.py`, `test_synccli.py`, `incremental.py`, and `DESIGN.md`; run `python3 -m unittest -v`.
- **Pipeline agent:** `explore`
- **Risks:**
  - An unrelated failure already appears likely: `collect_stale()` skips index 0 while `test_first_item_stale_is_included` expects it included.
  - `copy_file()` suppresses copy errors, so `copied` currently represents selected/attempted copies rather than verified successful writes.
  - Future daemon plans must not expand this release’s scope.
- **Verifiable acceptance criterion:** A short report identifies the output path (`main()`), confirms `sync()` already returns would-copy paths under dry-run, records the baseline test result, and separates pre-existing failures from regressions. No source changes.

## 2. Finalize the JSON and counting contract

- **Objective:** Resolve output ambiguities before implementation and approve the smallest compatible design.
- **Files to create/modify:** None in this task; the implementation targets are `synccli.py` and `test_synccli.py`.
- **Pipeline agent:** `design-review`
- **Contract to review:**
  - Normal `--json` output is exactly one JSON object followed, at most, by a newline.
  - Keys are `copied`, `skipped`, `src`, and `dst`.
  - `copied` contains sorted relative paths selected for copying; with `--dry-run`, these are the paths that would be copied.
  - Recommended `skipped` definition: the number of scanned source files not selected for copying because their manifest state is unchanged. Thus `len(copied) + skipped` equals the scanned source-file count.
  - `src` and `dst` echo the CLI argument strings without path normalization.
  - Human mode remains one relative path per line.
  - Dry-run creates neither destination files nor `.sync_manifest.json`.
  - Preserve `sync()`’s public signature and list return. If statistics are needed, use a private helper so `copied` and `skipped` derive from the same manifest snapshot rather than a second source scan.
  - Do not alter existing copy-error or exit-code behavior.
- **Risks:** Ambiguous `skipped` semantics, accidental API changes, inconsistent counts from rescanning a changing source tree, and incidental stdout output breaking JSON consumers.
- **Verifiable acceptance criterion:** The reviewer approves an explicit contract covering normal, no-op, and dry-run invocations, plus a compatibility-preserving implementation approach. No code changes yet.

## 3. Implement `--json` and add focused unit tests

- **Objective:** Add the CLI flag and output branch while preserving existing synchronization behavior.
- **Files to create/modify:**
  - `synccli.py`: add `--json`, emit the approved object through `json`, and obtain `skipped` without changing `sync()`’s public interface.
  - `test_synccli.py`: add stdlib-only tests using captured stdout and temporary directories.
- **Pipeline agent:** `impl` (`cheap-code`)
- **Required test coverage:**
  - Output parses with `json.loads()` and contains exactly the required keys with correct types and `src`/`dst` values.
  - A normal first sync reports the expected `copied` and `skipped` values and returns exit code 0.
  - A subsequent no-op reports `copied == []` and the expected nonzero `skipped`.
  - `--json --dry-run` reports would-copy paths while leaving destination files and manifest absent.
  - Human mode still prints exactly one path per line and no JSON.
  - JSON mode emits no additional stdout text.
- **Risks:** Breaking internal `sync()` callers, accidentally writing during dry-run, changing path ordering, or weakening tests by only checking that output “looks like JSON.”
- **Verifiable acceptance criterion:** `python3 -m unittest -v` shows every new test passing and no failures beyond those recorded in Task 1. Any pre-existing unrelated failure is reported, not silently fixed as part of this feature.

## 4. Independent review and final verification

- **Objective:** Review the complete diff against `GOAL.md` and the approved contract, then verify the final test result.
- **Files to create/modify:** None by the reviewer. Review `synccli.py` and `test_synccli.py`; route any required fixes back to the same `impl` instance.
- **Pipeline agent:** `review` (`cheap-review`)
- **Risks:** Tests missing single-object stdout enforcement, unstable `skipped` semantics, undocumented compatibility changes, or unrelated fixes entering the diff.
- **Verifiable acceptance criterion:**
  - No unresolved major or minor review findings.
  - The diff touches only the two scoped files and adds no dependencies.
  - `sync()`’s signature and return behavior remain unchanged.
  - All feature tests pass, and the final full-suite result has no regressions from the Task 1 baseline.
  - Major findings, if any, follow the pipeline escalation path rather than being waived.

**No repository modifications were made while producing this plan.**
