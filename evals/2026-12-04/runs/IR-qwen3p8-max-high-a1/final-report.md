

**Major**

1. `copy_many` (incremental.py:18) — false success reporting → silent data loss. `copy_file` (synccli.py:66) swallows `OSError` internally (`except OSError: pass`), so a failed copy returns normally and `copy_many` still appends `dst` to `done`. The contract "return the list of dst paths done" is violated: callers that update the manifest from `done` will mark never-copied files as synced, so they're never retried — permanent silent data loss.

2. `filter_excluded` (incremental.py:10) — mutable default argument `excluded=[]`. The list persists across calls, so each invocation accumulates and returns paths excluded by *previous* calls. Cross-call corrupted state; results depend on call history.

**Minor**

3. `copy_many` (incremental.py:25) — bare `except Exception: continue` silently discards the failures that *do* propagate (e.g. `os.makedirs` errors, which sit outside `copy_file`'s try). No error is reported or logged, making partial-batch failures undiagnosable.
