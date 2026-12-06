**Verdict:** polling is defensible, but several stated guarantees are false. Rewrite the integrity, locking, recovery, and debounce sections before implementation.

### Correctness blockers

- **Size + whole-second mtime will silently miss edits.** Same-size writes within one second—and tools that preserve timestamps—leave no detectable change. Use `st_mtime_ns` plus size, version the manifest format, and optionally add hashing/verification for metadata-preserving changes. “Mtime is guaranteed to change on every edit” is incorrect.

- **Post-copy `stat` does not prevent truncated destinations.** Direct writes expose partial files to readers and leave them after a crash. A source can also change without the final metadata revealing it. Copy to a temporary file on the destination filesystem, then atomically `os.replace()`; validate the source through the same open descriptor before/after copying.

- **The locking sections contradict each other.** A per-cycle lock cannot guarantee a single writer. Releasing it before a whole-manifest rewrite permits lost updates; independent entries do not “merge cleanly”—the last writer wins. Hold an OS-backed exclusive lock for the daemon’s entire lifetime, including recovery and commits.

- **The journal does not make an in-place manifest rewrite safe.** A torn manifest may be unparseable, leaving nothing valid to replay into. Journal durability, replay sequencing, and truncation/checkpointing are also unspecified. Use atomic manifest replacement, define fsync ordering according to the required crash model, and compact the journal only after a durable manifest commit.

- **The debounce latency claim is impossible.** Continuously changing files can reset the quiet period forever. Conversely, a 200 ms quiet period cannot be observed reliably with 500 ms scans. Use a monotonic clock, require stability across observations, and define a maximum-age policy—or acknowledge that continuously written files may remain pending.

### What breaks under real load

- **The scan-headroom assumption is too optimistic.** One warm-cache measurement excludes cold caches, directory enumeration, antivirus/indexing, slow filesystems, and copy work. Measure p95/p99 scan and full-cycle latency during build bursts before rejecting watchers; adaptive polling or watchers with rescan fallback remain reasonable.

- **The pending dict is not backpressure.** It is bounded by tree size, not “one poll’s worth of changes.” Slow copies, retries, or repeatedly changed files accumulate work, while synchronously draining all eligible files delays the next scan. Add per-path coalescing, bounded copy work, chunked I/O, and oldest-pending-age metrics.

- **Frequent full-manifest rewrites can dominate the workload.** Commit only when dirty; otherwise a 50,000-entry JSON document becomes continuous serialization and disk traffic.

- **Deletion and error handling risk data loss or retry loops.** Never treat an incomplete/erroring scan as authoritative and mass-delete destinations. Reconcile only successful scans, distinguish permanent disappearance from transient errors, and add per-file backoff.

### Change first

1. Replace whole-second change detection.
2. Require atomic destination copies.
3. Make the instance lock process-lifetime.
4. Specify an actually recoverable manifest/journal protocol.
5. Rework debounce/backpressure and re-benchmark the complete cycle under burst load.
