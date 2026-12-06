Do not build `--verify` or journal compaction on the current state protocol unchanged.

1. **Crash safety is the first thing to fix.** `commit_manifest()` truncates the manifest in place (`state.py:31-34`); a crash can leave invalid JSON that prevents startup. `run()` never calls `replay_journal()` (`syncd.py:63-71`), and a delta journal cannot rebuild a destroyed manifest anyway. Use temp-file + fsync + atomic rename, replay before scanning, tolerate a torn final journal line, and compact only entries covered by a durable commit.

2. **The lock does not guarantee one writer.** Check-then-create races (`state.py:39-44`), any exception leaves a stale lock, and releasing before commit explicitly permits overlapping instances (`syncd.py:65-70`). Concurrent read/modify/write commits lose updates; entries do not “merge cleanly.” Use an atomic lifetime lock with stale-lock recovery and `try/finally`; `--verify` must acquire the same lock.

3. **Copies can publish corrupt files.** `flush_one()` writes directly into `dst`, then marks synced and journals even when the post-copy stat differs (`syncd.py:46-61`). Crash, disk-full, or a concurrent reader can observe truncated/mixed content. Copy to a temp file in `dst`, stream with bounded memory, verify, atomically rename, then journal and mark synced.

4. **`size + int(mtime)` is not a correctness guarantee.** Same-size rewrites within one second or preserved mtimes are missed (`DESIGN.md:58,72-73`). A `--verify` based on it can report clean while contents differ. Use nanosecond timestamps for the fast path and content hashes for a real audit. Verify must also inspect `dst`; comparing source state to the manifest does not detect a deleted or corrupted destination file.

5. **Normal build races will kill the daemon.** There is no handling for ENOENT, permissions, or file/directory transitions, contradicting `DESIGN.md:49-51`. The first vanished source file crashes the loop and leaves the lock behind. Also, `os.walk()` silently skips unreadable directories; treating an incomplete scan as authoritative would mass-delete `dst`. Require a complete successful scan before deletions.

6. **The load and memory claims are wrong.** The 100 ms scan figure is warm-cache best case. The daemon rewrites the entire manifest twice per second even when idle, reads whole files into RAM, and never evicts `observed`/`synced`; pending work is not bounded by one poll. Commit only when dirty, chunk copies, evict stale state, and add bounded work/backpressure.

7. **Timing and deletion claims need correction.** A 500 ms poll makes the 200 ms quiet period ineffective as specified, and `time.time()` is unsuitable for elapsed-time decisions. Per-file debounce also does not give consumers a consistent multi-file tree. Deletion/reconcile is not implemented at all, so `missing_in_src` needs an explicit policy that deletes only on confirmed source absence, not scan errors.
