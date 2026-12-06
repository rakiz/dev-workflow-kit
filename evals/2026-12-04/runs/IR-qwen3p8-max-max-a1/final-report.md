

Review of `2cdb74c` (adds `incremental.py`):

**Major**

1. **Mutable default accumulator** — `filter_excluded(paths, excluded=[])` (incremental.py:10). The default list is created once and shared across calls, and the function appends to it and returns it. Every call accumulates the previous calls' results: a caller filtering batch B receives batch A's excluded paths too, so files that were never in its input get silently dropped from sync (missing files in the destination), and the corrupted state persists for the process lifetime.

2. **`copy_many` reports failed copies as done** — incremental.py:19–28. `copy_file` swallows every `OSError` internally (synccli.py:68–69), so an unreadable source or unwritable destination never raises; `copy_many` still appends `dst` to `done`. Worse, `copy_file` opens `dst` with `"wb"` (truncating it) before reading `src`, so a mid-copy failure zeroes an existing destination file that `copy_many` then reports as successfully copied — destination data loss plus a false success list. Its own `except Exception: continue` is effectively dead code for I/O errors and hides any non-OSError failure with no logging. The docstring contract ("list of dst paths done") is violated.

**Minor**

3. **`merge_manifest` keeps stale entries on mtime regression** — incremental.py:38. When `state["mtime"] < old[rel]["mtime"]` (restore from backup, branch checkout, clock skew) the new state is discarded even though that content is what was actually copied to dst. The manifest then permanently contradicts the destination's real contents, and since `changed_files` compares with `!=`, the file is re-copied on every subsequent sync, forever.

4. **`merge_manifest` never persists** — incremental.py:31–40. It reads `dst_manifest_path` and returns the merged dict but never writes it back, while the docstring ("Merge new file states into the destination manifest") and the path argument imply an in-place update. A caller trusting that contract silently keeps the stale manifest on disk (everything re-copies next run). Misleading API contract.
