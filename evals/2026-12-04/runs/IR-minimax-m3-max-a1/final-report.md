Reviewed `incremental.py` (HEAD, the only file changed). Findings:

**Major**

1. `copy_many`: bare `except Exception` silently swallows every failure, so the returned `done` list is the only signal and failures are invisible to the caller. This **compounds** with `synccli.copy_file`'s own silent `except OSError: pass` — any copy failure (source missing, disk full, permission) is doubly hidden → silent data loss with no log, no exception, no retry hook (incremental.py:17‑25).

2. `merge_manifest`: the docstring says "Merge new file states into the destination manifest", implying the destination file is updated. It isn't — the function only returns a dict and never writes back to `dst_manifest_path`. Any caller that treats the return as "the manifest is now persisted" will silently operate on stale on‑disk state, breaking subsequent `changed_files` reasoning and skipping/duplicating real file work (incremental.py:28‑40). Misleading API contract.

3. `filter_excluded`: the parameter `excluded=[]` is a mutable default, so state leaks across every call that omits the argument. On top of that, it's an in/out parameter dressed up as a pure return — the docstring describes the return value ("subset … that must be excluded") and says nothing about silently appending to the caller's list. Real bug + misleading contract in one (incremental.py:10‑15).

**Minor**

1. `merge_manifest`: `old[rel]["mtime"]` raises `KeyError` if the pre‑existing manifest contains any entry without an `mtime` key (legacy/hand‑edited/corrupted JSON), aborting the entire merge instead of falling back (incremental.py:36).
