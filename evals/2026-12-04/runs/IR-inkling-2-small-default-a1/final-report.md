Review of HEAD (4a212f3, `incremental.py` vs synccli.py):

**Major**

1. **`copy_many` reports failed copies as done** — `copy_file` (synccli.py:64-70) swallows `OSError` and returns normally, so the `try/except` at incremental.py:22-26 almost never triggers. Every attempted `dst` lands in `done` even when the source was unreadable or nothing was copied. A caller feeding `done` into a manifest update will record files as synced that never reached dst — silent data divergence. Additionally, bare `except Exception: continue` gives no failure reporting at all. (Also note: a mid-write failure leaves a truncated dst — that flaw is in `copy_file`, pre-existing but exercised here.)

2. **`merge_manifest` keeps stale state on mtime regression** (incremental.py:38) — freshness is decided by `old[rel]["mtime"] <= state["mtime"]` alone; size/content are never compared. If a file's mtime goes backwards (git checkout/restore, tar extract with preserved times, clock skew) while content changed, the old entry wins and the merged manifest claims dst is up to date when it isn't. synccli's own `changed_files` uses full-state inequality; this is a silent-staleness regression for the incremental path.

**Minor**

3. **Mutable default argument** `excluded=[]` (incremental.py:10,13-15) — the list is shared across calls, so results accumulate stale paths from every previous invocation. Classic bug; first call is fine, all later calls are contaminated.

4. **`merge_manifest` never writes the merge back** — it reads `dst_manifest_path` and returns the merged dict but leaves the file untouched. Given the name and the path argument, callers will reasonably expect the destination manifest to be updated; persisting (or its absence) is left to an undocumented caller obligation. Misleading contract; if nothing downstream writes the file, the merge is silently dropped.

5. **Deletions never propagate** — `merged = dict(old)` (line 36) keeps entries absent from `new_manifest` forever. The destination manifest accretes phantom entries for deleted source files; nothing in the API can prune them.

6. **No tolerance for a corrupt destination manifest** (lines 33-35) — `json.load` on a truncated/invalid `dst_manifest_path` raises and aborts; also assumes every entry has `mtime` (KeyError otherwise). One bad file kills the whole merge.

7. **`filter_excluded` misses absolute paths** (line 13) — `p.split(os.sep)[0]` is `""` for absolute paths, so top-level `.git/...` exclusions silently don't apply; and the docstring/name read like "the paths to keep" when the function returns the inverse (the excluded subset) — easy to wire up backwards.

No defects found in the GOAL/DESIGN docs (they describe a different, unstarted feature); they don't alter the above.
