Reviewed commit `e8ee5a9` ("v0.2: add exclude filter, batch copy and manifest merge"), which adds `incremental.py`. Real defects only:

1. **`filter_excluded` — mutable default argument `excluded=[]`** (major). The default list is created once and mutated on every call (`excluded.append(p)`), so results accumulate across unrelated calls: call 2 returns call 1's exclusions plus its own. Corrupted state that silently grows, and the returned list aliases the shared default — a caller mutating it poisons all future calls.

2. **`copy_many` — reports failed copies as done** (major, data-loss risk). `copy_file` (existing code) swallows `OSError` and returns normally on failure, so a failed copy never raises and its `dst` is appended to `done` anyway. Callers receive a "successfully copied" list containing files that were never copied; if that list feeds a manifest update (the obvious use alongside `merge_manifest`), the destination manifest records files as synced when they aren't — the classic silent data-loss path for an incremental sync tool.

3. **`copy_many` — blanket `except Exception: continue` with no error surfacing** (minor, misleading API contract). Independent of #2, any real error (e.g. `TypeError` from a malformed pair, `KeyboardInterrupt`-adjacent failures) vanishes without trace; the docstring promises "the list of dst paths done" but gives the caller no way to distinguish partial failure from success.

4. **`merge_manifest` — unguarded `old[rel]["mtime"]` access** (minor). Any pre-existing manifest entry lacking the `"mtime"` key (older-format or hand-edited manifest) raises `KeyError` instead of being treated as stale/overwritten, crashing the merge on exactly the kind of legacy state a merge function exists to absorb.

5. **`filter_excluded` — semantic mismatch in `EXCLUDE_TOP_DIRS`** (minor). The set mixes directory names with a filename (`.sync_manifest.json`) and only matches `p.split(os.sep)[0]`, so a nested `sub/.sync_manifest.json` or `sub/__pycache__/...` is not excluded. If nested manifests/caches occur, they get synced contrary to the filter's evident intent; the name "TOP_DIRS" undersells that it also (only at top level) matches a file.

Not counted as defects: the `<=` in `merge_manifest` (equal-mtime overwrite is benign), and `merge_manifest` not handling deletions (consistent with a "merge" contract, and the base `sync()` doesn't handle deletions either).
