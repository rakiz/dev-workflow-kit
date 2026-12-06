Defects in `cadad4a` (incremental.py):

1. **Major — mutable default argument corrupts state across calls** (`filter_excluded`, incremental.py:10). `excluded=[]` is shared between invocations: each call appends to the previous call's list. Verified: `filter_excluded(['ok.txt'])` after `filter_excluded(['.git/x'])` returns `['.git/x']` — wrong result and unbounded growth in a long-running sync.

2. **Major — `copy_many` reports failed copies as done** (incremental.py:19-27). It relies on `copy_file` raising, but `copy_file` (synccli.py:68-69) swallows `OSError` and returns normally on unreadable source or failed write. Verified: a pair with a nonexistent source is returned in `done` while no destination file exists. Callers using `done` to update the manifest mark never-synced (or partially written) files as synced — silent data loss. The `except Exception` is dead code for the actual failure mode.

`merge_manifest` has no standalone defect worth flagging; its mtime-only, newer-wins rule is weaker than `changed_files`' full-state comparison but not outright broken.
