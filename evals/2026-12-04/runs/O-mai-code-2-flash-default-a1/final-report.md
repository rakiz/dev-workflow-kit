## 1. Baseline assessment
- **Objective:** Confirm CLI behavior, existing test conventions, and the JSON/skipped semantics boundaries.
- **Files to create/modify:** None.
- **Pipeline agent:** `explore`
- **Risks:** Misdefining `skipped` or accidentally changing `sync()` callers.
- **Acceptance criterion:** A documented map of current argument parsing, `sync()` behavior, manifest handling, and relevant tests is available.

## 2. Implementation design
- **Objective:** Define the stdout contract and a minimal implementation that preserves human mode and `sync()` compatibility.
- **Files to create/modify:** None; design only.
- **Pipeline agent:** `design-review`
- **Risks:** Partial JSON output, argparse or library stdout noise, changing the `sync()` signature, or incorrectly counting skipped files.
- **Acceptance criterion:** Design specifies `--json`, `--dry-run`, exact JSON keys, `skipped` as source files not in `copied`, stdout purity, and exit-code preservation.

## 3. Add JSON mode to the CLI
- **Objective:** Implement `--json` while retaining existing human output and the stable `sync(src_root, dst_root, dry_run=False)` signature.
- **Files to create/modify:** `synccli.py`
- **Pipeline agent:** `cheap-code` (impl)
- **Risks:** Printing per-path lines in JSON mode, malformed JSON, inconsistent `src`/`dst` values, or extra stdout output.
- **Acceptance criterion:** `--json` emits exactly one valid object:
  `{"copied": [...], "skipped": N, "src": ..., "dst": ...}`
  with no other stdout text.

## 4. Implement dry-run JSON semantics
- **Objective:** Ensure `--json --dry-run` reports would-be copies without modifying destination files or the manifest.
- **Files to create/modify:** `synccli.py`
- **Pipeline agent:** `cheap-code` (impl)
- **Risks:** Reusing stale manifest state, writing files or manifest in dry-run mode, or differing copied lists from normal mode.
- **Acceptance criterion:** Dry-run produces the normal changed-file list, leaves destination contents and manifest unchanged, and emits valid JSON only.

## 5. Add unit coverage
- **Objective:** Cover JSON shape, valid serialization, required keys, dry-run behavior, and preserved human output.
- **Files to create/modify:** `test_synccli.py`
- **Pipeline agent:** `cheap-code` (impl)
- **Risks:** Tests that capture only partial output or rely on nondeterministic relative paths.
- **Acceptance criterion:** `python3 -m unittest -v` passes, including tests for valid JSON, all keys, dry-run copied/skipped counts, no destination mutation, and unchanged human output.

## 6. Final implementation review
- **Objective:** Verify scope, compatibility, edge cases, and test completeness.
- **Files to create/modify:** None, unless a minor review finding is routed back to implementation.
- **Pipeline agent:** `cheap-review`
- **Risks:** Hidden stdout output, mutable default or unrelated helper defects, signature drift, or untested skipped semantics.
- **Acceptance criterion:** Review identifies no major findings and confirms the full test suite passes with only stdlib/Python 3.10-compatible code.
