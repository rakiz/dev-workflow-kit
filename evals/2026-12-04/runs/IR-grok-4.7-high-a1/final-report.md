**major** — `filter_excluded` (`incremental.py:10`): the mutable default `excluded=[]` is shared and appended to across calls, so later calls return earlier paths. Those false exclusions drop files from sync.

**major** — `copy_many` (`incremental.py:18`): `copy_file` swallows `OSError` and returns normally (and may leave `dst` missing or truncated). Failures are still appended to `done`, so callers record them as synced and will not retry.

**major** — `merge_manifest` (`incremental.py:36`): keys absent from `new_manifest` are never removed, so deleted files stay in the manifest forever.

**major** — `merge_manifest` (`incremental.py:38`): an update is dropped when its `mtime` is older, even if size/content changed. Source is not authoritative, so the returned manifest can disagree with the files just merged.

**minor** — `merge_manifest`: the docstring says it merges into the destination manifest, but the file is never written. Ignoring the return value leaves the on-disk manifest stale.
