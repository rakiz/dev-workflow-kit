Review of `db7f573` (`incremental.py`). Confirmed by running the new functions:

**Major**
1. `filter_excluded(paths, excluded=[])` — mutable default argument (incremental.py:10). The list is shared across calls: a second call returns paths from earlier invocations (`filter_excluded(["keep.txt"])` → `['.git/x']`), so the "excluded" set a caller filters by is wrong/stale. Use `excluded=None`.
2. `merge_manifest` ignores deletions and keeps stale entries forever (incremental.py:35-40). It starts from `dict(old)` and only overwrites keys present in `new_manifest`, so a file deleted from the source stays in the manifest claiming it is synced. The design (DESIGN.md) rewrites the manifest wholesale each poll; this merge contradicts that and leaves corrupted state.
3. `merge_manifest` freshness check is mtime-only, ignoring `size` (incremental.py:38). Verified: an old entry with mtime 5 / size 1 beats a new entry with mtime 3 / size 2, so the true newer state is silently dropped. Compare the whole state (like `changed_files` does) rather than `mtime` alone.

**Minor**
4. `copy_many` swallows all exceptions (`except Exception: continue`, incremental.py:24), including programming errors, with no logging — silent partial batches (DESIGN.md requires logging unreadable files, and `copy_file` already swallows `OSError`, making the `except` only mask real bugs).
5. `merge_manifest` crashes on a corrupt/partial manifest (`json.load` raises on malformed JSON; `old[rel]["mtime"]` raises `KeyError` on an entry missing `mtime`) — no error recovery despite a sync tool running unattended.
6. `merge_manifest` docstring says "Merge ... into the destination manifest" but only returns a dict — never writes to `dst_manifest_path`. A caller who forgets to write it silently loses the merged state. (Also the mtime-only comparison means files whose mtime moved backward — e.g. restored from backup — never get re-merged.)

Not defects: the `EXCLUDE_TOP_DIRS` top-segment matching itself is consistent with `scan_files`' relative paths and works as documented.
