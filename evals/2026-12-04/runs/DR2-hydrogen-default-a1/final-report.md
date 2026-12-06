### Major Risks & Wrong Assumptions

1. **Whole-second `mtime` + no content hash misses edits (`Rollout`, `Rejected alternatives`)**
   - `state.py`'s `snapshot()` truncates `mtime` to whole seconds. Two writes within the same second (build scripts, codegen, `sed -i`) that keep the same file size are completely invisible.
   - Worse: if `syncd` copies a file mid-write at `t=1.2s` and the writer finishes at `t=1.8s` at the same size, `syncd` records `mtime=1` and **never syncs the final bytes**. Tools that preserve `mtime` (`cp -p`, `tar`, `git`) also go undetected.

2. **In-place manifest rewrite + journal replay corrupts state on crash (`Crash safety`)**
   - Rewriting the manifest in place (truncate + write) is not atomic; a crash mid-write leaves a truncated/corrupt manifest.
   - Journal replay only helps if the journal contains the *entire* history since `t=0` (unbounded growth) or if the manifest is never corrupted. Once you truncate/checkpoint the journal, a crash during an in-place manifest rewrite loses all prior entries.

3. **Lock scope contradicts single-instance guarantee (`Single instance`, `Lock scope`)**
   - Releasing the lock before the manifest commit creates a race window: a second `syncd` can start, read the *stale* manifest before instance 1 commits, copy stale/conflicting files into `dst`, and race on the in-place manifest rewrite.
   - A bare PID file without `flock`/`fcntl` advisory locking is also racy on crash/PID reuse.

4. **500 ms poll vs. 200 ms debounce math is broken (`Scan`, `Debounce`)**
   - A 500 ms poll cannot measure a 200 ms quiet period. Either you wait until the next poll (`1.0–1.5s` actual latency, not `<700ms`), or you sleep inside the loop and miss the poll budget.
   - Restarting the quiet period on every observed change means a continuously written file **starves** and never syncs until writing stops—contradicting the claim that latency stays bounded while a file is being written continuously.

5. **Direct write to `dst` leaves partial files visible (`Integrity`)**
   - Re-statting `src` *after* writing directly to `dst` does not prevent `dst` from holding a truncated/torn file while the copy is in flight or until the next poll completes. Any reader in `dst` sees corrupt data.

6. **Journal doesn't record deletions (`Crash safety`, `Deletions`)**
   - Only completed copies are journaled. A crash between deleting a file from `dst` and committing the manifest leaves the manifest out of sync with `dst`.

---

### What Will Break Under Real Load

- **Cold-cache / burst poll overruns:** `os.walk` + `stat` on 50k files only stays under 100 ms on a warm page cache. Under a build burst (heavy disk I/O, macOS APFS, or cold cache), scanning + synchronous copying of hundreds of files will blow past 500 ms, stalling subsequent scans and dropping the daemon behind.
- **Idle CPU/battery burn:** Polling 50k files at 2 Hz = 100k+ `stat` syscalls/sec continuously on a developer laptop even when nothing changes.
- **Vanished-file retry loop:** Retrying a file that vanished between scan and copy (`Errors`) makes no sense if it was deleted; it should trigger deletion/cleanup, not a retry.

---

### Decisions to Change First (Before Coding)

1. **Use `mtime_ns` + `size` (and `inode`/`ctime_ns`)** in the manifest instead of whole-second `mtime`.
2. **Make manifest commits atomic (`tmp` + `fsync` + `os.replace`)**—only rewrite when dirty, and truncate the journal *after* the atomic rename. Record deletions in the journal too.
3. **Hold an `flock` lock for the entire daemon lifetime**, never per-cycle.
4. **Copy atomically into `dst`** (write to a hidden temp file on `dst`'s filesystem, re-stat `src`, then `os.replace` into place—or discard if `src` changed).
5. **Fix scan/debounce architecture:**
   - Replace `os.walk` with `os.scandir` (or better: OS watchers via `FSEvents`/`inotify` with periodic rescan fallback).
   - Decouple scanning from copying (bounded batch or worker queue) and add a max-age cap on debounce so continuously written files don't starve.
