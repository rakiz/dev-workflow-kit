- **Manifest writes are not atomic** (`DESIGN.md:32-34`). Crash corruption can prevent startup; journal replay cannot repair an unreadable manifest. Use temp+fsync+rename.
- **Destination copies are not crash-safe** (`:26-28`). Writing directly to the final path can leave truncated files falsely considered synced. Copy to a temp file and atomically replace.
- **Journal replay is only conceptual.** Restart currently does not reconstruct state before scanning, so crash recovery guarantees do not hold.
- **Single-instance locking is racy** (`:41-48`). Locking only per poll permits concurrent commits and lost manifest updates; hold an exclusive lock for the daemon lifetime.
- **Change detection is unsound** (`:57-58`). Second-resolution `mtime` plus size misses same-second, same-size edits. At minimum use `mtime_ns`; likely add a cheap hash.
- **The 50k-file scan assumption is wrong** (`:13-15`, `:55-56`). A full stat pass can exceed 1 second, saturating a 500 ms poll loop. Benchmark the target filesystem, then choose longer polling or watcher-based invalidation with rescan fallback.
- **Debounce never completes for continuously written files** (`:16-20`). Add a maximum wait; the claimed latency bound is otherwise false.
- **Per-cycle full-manifest parsing/writing and whole-file buffering will collapse under load.** Keep state in memory, commit only changed state, and stream copies.
- **Reconcile/deletion semantics are undefined.** Without tombstones and pruning, deleted sources can reappear or remain permanently divergent.
- **Errors are not contained.** Vanished files, permission failures, FIFOs, and malformed filenames can stop or hang the daemon; isolate each file and accept only regular files.

Change first: **atomic writes/recovery, lifetime locking, then change detection and scan strategy**.
