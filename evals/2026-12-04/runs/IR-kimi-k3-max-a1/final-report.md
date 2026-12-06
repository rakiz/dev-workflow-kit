Reviewed `git show HEAD` (1ad93cb, adds `incremental.py`). Real defects:

**1. `filter_excluded` — mutable default argument (severity: major)**
`def filter_excluded(paths, excluded=[])` shares one list across all calls. Results leak between invocations: the second call `filter_excluded(["foo.txt"])` returns `[".git/config"]` (leftover from the first call) instead of `[]`. Corrupted state that compounds: every path ever excluded stays "excluded" forever, so files from earlier batches are silently never synced again → data loss, and the function's contract ("the subset of *paths* that must be excluded") is wrong on every call after the first.

**2. `copy_many` — `done` lists files that were never copied (severity: major)**
The `try/except` around `copy_file(src, dst)` is nearly dead code: `copy_file` (synccli.py) already swallows `OSError` internally for read/write failures and returns normally. Only `os.makedirs` errors propagate. So a failed copy lands in `done` exactly like a successful one. The returned "list of dst paths done" is a misleading contract; a caller trusting it (e.g., to mark files synced in a manifest) would permanently skip files that were never copied → silent data loss. Failures also vanish without a log line, contrary to the project's stated error policy in DESIGN.md ("log to stdout and continue").

No other real defects found. (`merge_manifest`'s stale-entry retention and `EXCLUDE_TOP_DIRS` containing a filename are design/naming nits, not bugs.)
