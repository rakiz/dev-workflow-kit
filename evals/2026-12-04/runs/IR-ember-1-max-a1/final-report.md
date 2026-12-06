Review of commit `78c3e6f` (v0.2):

**Major**
- `filter_excluded(paths, excluded=[])` (incremental.py:11) — mutable default argument. The `excluded` list persists across calls, so excluded paths from earlier invocations leak into every later call's result, progressively corrupting filter results.

**Minor**
- `copy_many` (incremental.py:24-26) — bare `except Exception: continue` silently drops failed copies with no error propagation or logging; a sync can report partial success as success (silent data loss risk).
- `merge_manifest` (incremental.py:34) — `json.load` on an existing manifest has no handling for corrupt/invalid JSON, so one bad manifest file crashes the whole merge instead of being treated as empty.
- `merge_manifest` (incremental.py:37) — `old[rel]["mtime"]` raises `KeyError` if any pre-existing entry lacks the `mtime` key (e.g. manifest written by an older version).

No other real defects; nothing style-level reported per request.
