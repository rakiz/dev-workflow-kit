- **Major — `incremental.py:23–24`: Failed copies are reported as successful.** `copy_file` suppresses `OSError`, so `copy_many` adds the destination to `done` even when the source was unreadable or the destination was only partially written. A caller relying on `done` can treat missing or corrupted data as synchronized.

- **Major — `incremental.py:38–39`: Manifest merging discards valid changes with older timestamps.** If a source file is restored or replaced with a version whose mtime is older than the recorded state, the merge keeps the old state even if the file contents and size changed. The resulting manifest no longer describes the synchronized file.

- **Minor — `incremental.py:10–15`: Exclusions leak between calls.** The default `excluded` list is shared across invocations. For example, after filtering `[".git/config"]`, filtering an empty list still returns `[".git/config"]`.

- **Minor — `incremental.py:30–40`: The destination manifest is never updated.** The function reads the file and returns a merged dictionary, but its contract says it merges states into the destination manifest. Callers relying on that contract leave the persisted manifest unchanged.
