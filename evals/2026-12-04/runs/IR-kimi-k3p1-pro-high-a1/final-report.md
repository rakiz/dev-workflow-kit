- **Major — `incremental.py:23-24`**: `copy_many()` reports failed copies as completed. `copy_file()` suppresses `OSError` and returns normally, so `done.append(dst)` runs even when the source could not be read or the destination could not be written. A failed write may also leave an existing destination truncated, while callers believe the copy succeeded.

- **Minor — `incremental.py:10-15`**: The mutable default `excluded=[]` is shared across calls. Excluded paths from earlier invocations leak into later results, and caller mutations of a returned list affect subsequent calls.

- **Minor — `incremental.py:38-39`**: `merge_manifest()` discards a new file state whenever its mtime is older than the stored one, even if the file’s size or other state changed. Checkouts, restores, and timestamp-preserving copies can legitimately move mtimes backward, leaving stale manifest metadata and causing incorrect or repeated change detection.
