Review of HEAD (`ad4ea28`), the only file added being `incremental.py`. Real defects:

## Major

**1. `filter_excluded` — mutable default argument corrupts results across calls** (`incremental.py:9-13`)
`excluded=[]` is created once at function definition. Every call without an explicit list appends into *the same list* and returns it, so the second call returns the union of all previous calls' results. In a batching workflow (filtering per poll/batch), stale paths come back from nowhere and get excluded from sync → files silently never copied. It also mutates a caller-supplied list while the docstring advertises a pure "return the subset" contract. This is corrupted return state, not a style nit — and tests can't catch it since a single-call test passes.

**2. `copy_many` — success overstated; truncated destinations counted as "done"** (`incremental.py:16-27`)
`except Exception: continue` records "no exception" as success and discards all failure info. But its callee `copy_file` (synccli.py:62-69) swallows OSError **after** `open(dst, "wb")` has truncated the destination — a mid-copy read/write failure (disk full, source vanishing mid-read) leaves a partially written or empty dst, then returns normally. Result: `copy_many` appends that dst to `done` as fully copied. Silent, invisible corruption; the caller can't even log it (DESIGN.md explicitly requires logging unreadable files, so this violates the stated error contract too).

**3. `merge_manifest` — records files as synced regardless of copy outcome; mtime-only comparison** (`incremental.py:30-40`)
- No link to what was actually copied, and the sibling `copy_many` throws failure info away, so the "batch copy then merge" flow cannot know failures happened: merging the fresh states marks a file that failed to copy as up-to-date → it is never retried → **permanent data loss at destination**.
- The comparison `old[rel]["mtime"] <= state["mtime"]` uses mtime only, while every other manifest operation (`changed_files`, `sync`) compares `{size, mtime}`. A file whose size changed without an mtime change (timestamps preserved by copy/checkout, `touch`) keeps the stale entry → wrong manifest state and re-copy loops in the incremental flow.

## Minor

**4. `merge_manifest` crashes on schema drift** (`incremental.py:35`) — `old[rel]["mtime"]` raises `KeyError` on entries missing the key (or non-dict entries) instead of defaulting to "take the new state".

**5. `merge_manifest` never removes deleted files** — entries for files deleted from src survive every merge; the destination manifest accumulates ghosts and drifts from the real tree (deletion propagation can never be built on it).

**6. `filter_excluded` separator assumption** (`incremental.py:11`) — `p.split(os.sep)` fails for `/`-separated paths (e.g. paths read from manifests on Windows), so `.git`/`__pycache__` content gets synced there; the contract also doesn't say what to do with nested dot dirs, which only `scan_files`'s pruning happens to cover.
