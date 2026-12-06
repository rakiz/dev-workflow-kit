## Change these decisions first

1. **Fix change detection.** The existing snapshot stores mtime in whole seconds (line 72), so same-size edits within a second can be missed. Even nanosecond mtime can be preserved or restored. Define the required integrity guarantee; use content hashes where metadata alone cannot meet it.

2. **Publish copies atomically.** Re-statting after writing directly to `dst` detects some races but cannot prevent readers from seeing a partial file, or a crash from leaving one behind. Copy to a temporary file, verify the source state, then rename into place. A changing source may require retries.

3. **Redesign crash recovery.** An in-place manifest rewrite can leave an unreadable manifest; replay only helps if the journal is complete, durable and can be replayed independently. Define write/fsync ordering, atomic manifest replacement, journal checkpoints and truncated-record handling. Include deletions in the recovery protocol.

4. **Hold an exclusive lock for the daemon’s lifetime.** Lines 41–48 contradict each other: releasing the lock before commit permits two writers and lost manifest updates. A PID file alone also needs atomic acquisition and stale-lock handling. Include `synccli` in the same coordination scheme if it writes the same destination.

5. **Replace the latency and queue claims with capacity limits.** A continuously changing file can debounce indefinitely; changes arriving faster than copies complete accumulate across polls. Scans, slow storage and large files further extend latency. Define overload behavior, queue limits, retry policy and a measurable throughput/latency target.

6. **Make deletion conditional on a successful scan.** A transient traversal or permission error must not look like source deletion. Define rename, symlink and destination-inside-source behavior, and ensure retries cannot resurrect deleted files.

## Validate before choosing polling

The “under 100 ms” scan assumption needs measurements on cold caches, network drives and active build workloads. At 50,000 files every 500 ms, metadata traffic alone can dominate. Polling may still be suitable, but use a slower or adaptive interval or watchers plus periodic reconciliation if measurements warrant it. Log oldest pending age, scan/copy durations, failures and backlog—not just pending count.
