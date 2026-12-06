Review of `bf73adbe` (`incremental.py:1` - new file, 40 insertions):

**Major - `incremental.py:10` `filter_excluded(paths, excluded=[])` mutable default:**
Shared list singleton across calls. Call 1 `filter_excluded([".git/a"])` leaves `[".git/a"]` in the default; call 2 `filter_excluded(["x"])` returns `[".git/a","x"]` / leaks state, unbounded growth, wrong exclusion set. Corrupted state / data loss (files incorrectly skipped or kept).

**Major - `incremental.py:18` `copy_many` silent failure + misleading contract:**
`except Exception: continue` swallows all errors and returns `done` as if success. Caller cannot distinguish partial from full sync. Amplified by `synccli.py:62` `copy_file` which itself `except OSError: pass` - `copy_many` then does `done.append(dst)` even though no bytes were written. Results in manifest/DB believing file is synced while destination is missing/stale. Silent data loss, corrupted sync state, misleading API contract.

**Major - `incremental.py:30` `merge_manifest` never deletes:**
Only adds/updates keys from `new_manifest` (`incremental.py:37`). If file is deleted/renamed in source, old entry remains forever in `merged`. Destination never cleaned, manifest grows unbounded, `changed_files` / future syncs operate on stale state.

**Major - `incremental.py:38` `old[rel]["mtime"] <= state["mtime"]` source-not-authoritative:**
For incremental sync `new_manifest` (source truth) must win. This keeps destination if `old.mtime > new.mtime` (clock skew, restore, intentional rollback) - source change is silently dropped, destination stays stale. Also mtime-only check ignores content/size identity (inconsistent with `synccli.py:40` `changed_files` which uses full state equality).

**Minor - `incremental.py:7` `EXCLUDE_TOP_DIRS` contains file `".sync_manifest.json"` checked as directory:**
Test is `p.split(os.sep)[0] in EXCLUDE_TOP_DIRS` (`incremental.py:13`). Matches only top-level `".sync_manifest.json"` or `".git/..."`. Nested `sub/.sync_manifest.json` or `a/.git/b` is not excluded. Misleading constant name/contract, leaks internal manifest into sync.

