Reviewing HEAD (`390084b`, v0.2 — adds `incremental.py`).

**Major defects**

1. `copy_many` (`incremental.py:25`) — `except Exception: continue` silently swallows every copy failure. A partially or fully failed batch returns a normal-looking `done` list, indistinguishable from total success → silent data loss with no mechanism for the caller to detect or report what failed.

2. `merge_manifest` (`incremental.py:34`) — starts from `merged = dict(old)` and only ever adds/overwrites entries from `new_manifest`. Entries present in `old` but absent from `new_manifest` are never removed, so any file deleted at the source persists in the merged manifest forever → stale/corrupted sync state. The docstring ("Merge new file states ...") implies symmetric merge, which the implementation does not deliver.

**Minor defects**

3. `filter_excluded` (`incremental.py:10`) — `def filter_excluded(paths, excluded=[])` uses a mutable default argument. Any call that omits the second arg accumulates into one shared list across calls, polluting subsequent invocations.

4. `merge_manifest` (`incremental.py:40`) — `state["mtime"]` raises `KeyError` if any entry in `new_manifest` lacks an `mtime` key, with no validation; one malformed entry from the source crashes the whole merge.

No other defects found; missing-import, encoding, or `os.sep` concerns are style/portability nits, not included.
