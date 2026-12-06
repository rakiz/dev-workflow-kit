1. **[major] `copy_many` reports failed copies as successful** (incremental.py:18-27). `synccli.copy_file` swallows `OSError` internally (synccli.py:68-69), so the local `try/except` never fires: `dst` is appended to `done` even when no bytes were written. Callers trusting `done` will record unsynced files as synced — data loss.

2. **[major] `filter_excluded` uses a mutable default argument** (incremental.py:10). `excluded=[]` is allocated once and shared by every call that omits the argument, so exclusions from one call leak into all later calls. Under the proposed polling daemon (DESIGN.md:11) the list grows unbounded and eventually excludes unrelated paths, silently skipping them from sync.

3. **[major] `merge_manifest` judges freshness by `mtime` alone** (incremental.py:38), unlike `changed_files` which compares the full state including `size` (synccli.py:40). A change with an older recorded-but-different mtime (backup restore, `cp -p`/`touch -d`, clock skew) is rejected, leaving stale state in the manifest so the change is never synced.

4. **[minor] `merge_manifest` never persists the merge** (incremental.py:30-40). It takes `dst_manifest_path` and is documented as merging "into the destination manifest", but only returns a dict; a caller assuming the file was updated keeps syncing against a stale on-disk manifest.
