# Critique of DESIGN.md

The design is internally inconsistent and a few of its claims are false — the existing code (syncd.py, state.py) already violates several of them, which is a good early warning.

**Wrong assumptions (the ones to kill first)**
1. "mtime is guaranteed to change on every edit" — false. state.py:19 stores `int(st.st_mtime)` (1-second resolution); two edits in the same second with equal size compare equal and never flush. Content hashing is the wrong fix; nanosecond mtime internally (keeping the format for synccli compat) is the cheap one.
2. "The pending set is bounded by one poll's worth of changes" — false. If flush throughput < arrival rate (large files, slow dst, burst), the pending dict and per-file `read()` into memory grow unboundedly. No cap, no chunked copy.
3. "Latency stays under one poll + 200ms even while a file is being written continuously" — false. The quiet period restarts on every observed change; continuous writes mean unbounded delay. Add a max-age deadline.
4. "The reconcile step on the next poll deletes missing files from dst" — dangerous as designed. os.walk silently swallows permission errors (state.py:12); an unreadable subtree looks "missing" and would delete dst files. Deletions must be an explicit, conservative decision (exactly the GOAL `missing_in_src` question) — never default-on a transient scan.
5. "A plain rewrite is acceptable because a partially written manifest is repaired by journal replay" — partially wrong. A corrupt file fails `json.load` (state.py:27) → daemon dies, and there is no replay call anywhere in syncd.py. Corrupt manifest = replay-from-=empty = 50k re-copy. Tmp+rename+fsync for a ~100KB manifest is cheap; this rejection is backwards.
6. "Journal events are appended in the order copies completed, so the manifest after a restart reflects exactly the last copy" — not true when coding the §integrity rule: a mismatched requeue is a copy that is *not* clean, yet the current logic appends it and marks it synced (syncd.py:60-61). Replay would resurrect a stale state.
7. "Single instance... lock released as soon as the copy loop ends" — also wrong. A lock taken/released per cycle means two instances run concurrently during sleep and during the commit window; the "entries merge cleanly" claim is false (last plain-overwrite wins). And the lock is stale-forever after a crash (state.py:40) with no PID liveness check and no O_EXCL.

**Breaks under real load**
- Crash safety is nominal: no fsync anywhere (copy, journal, manifest). Power loss loses the journal replay path that the whole durability story rests on.
- Copy is not atomic: `open(dst, "wb")` in place; a crash mid-write leaves a truncated dst file, while the src is unchanged — subsequent polls see nothing to do, manifest stays clean, dst permanently corrupted. "never marked synced until a clean pass" is also violated unconditionally in syncd.py:60.
- `f.read()` loads the whole file into RAM (syncd.py:47); a single large file can OOM or stall the loop, which also blocks the next scan (single-threaded).
- Errors kill the daemon: `snapshot()` raises `FileNotFoundError` mid-walk, `flush_one` raises on a vanished src (both unhandled); "a transient source error never takes the daemon down" is not implemented.
- No handling of non-regular files: a FIFO/device under src blocks `open()` forever; symlinked files are followed and copied (loses link); hidden dirs silently excluded (state.py:14).
- Stale manifest entries never deleted (no reconcile implemented), so dst grows forever.

**Decisions to change before writing code**
1. Durability rule: chunked copy via tmp+rename+fsync for dst files; atomic manifest commit (tmp+rename+fsync); journal append+fsync. Truncate journal only after the fsynced commit — or drop the journal and rely on atomic commit + rescan-on-corrupt.
2. Single-instance lock held for the process lifetime (not per cycle), `O_CREAT|O_EXCL`, PID-liveness stale-lock recovery, signal handling.
3. Debounce deadline (max age regardless of quiet period); nanosecond internal mtimes.
4. Reconcile deletions: explicit policy (never delete on inconsistent scan; quarantine or report), walk errors abort the cycle.
5. Per-cycle and per-file try/except as a non-negotiable; explicit policy for symlinks/non-regular files.

Note GOAL's journal compaction (item 3) inherits this flaw: truncating after a non-fsynced, in-place commit destroys the repair path. It can only land after decision 1.
