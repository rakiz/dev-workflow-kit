Read DESIGN.md plus the existing `state.py`/`syncd.py` it describes. The design's safety claims don't survive contact with its own code. Ranked:

**1. Lock scope + non-atomic manifest commit — the worst decision (DESIGN.md:44-48, 59-61)**
"Entries merge cleanly" is false: commit is a full-file read-modify-write rewrite (state.py:31). Two instances in the unlocked window lose updates; `open("w")` truncation can hand the other instance half a JSON file. Worse, `load_manifest` raises on truncated JSON (state.py:28) *before* replay can ever run — the claimed "repair by journal replay" path is unreachable. Also `acquire_lock` is `exists()`+`open` TOCTOU (state.py:40) with no liveness check: after any crash, the stale lockfile blocks restart forever. Fix first: `O_EXCL`/`flock` + PID liveness, hold the lock through commit, tmp+rename commit. Rejecting tmp+rename on "write amplification" grounds is wrong — you already rewrite the manifest every cycle.

**2. Integrity claim is false; journal records torn copies (syncd.py:52-61)**
On mid-copy change, `flush_one` requeues but still sets `synced[rel] = state` and journals the *old* state — manifest now asserts a state `dst` doesn't hold. And the planned `--verify` (GOAL.md) compares src↔manifest, never reads `dst`, so it cannot detect exactly this. No fsync anywhere, so journal-vs-data ordering after power loss is also unguaranteed. Journal only on a clean post-copy check; verify must inspect `dst`.

**3. Whole-second mtime guarantees silent misses (state.py:19, DESIGN.md:57-58)**
"mtime is guaranteed to change on every edit" is wrong: same-second/same-size rewrites are invisible, and many tools preserve mtime. Your 200 ms debounce sits *below* the 1 s resolution it depends on. Use `st_mtime_ns`/`st_ctime_ns` (free, stdlib) — this forces an explicit decision on the synccli format-compat constraint (versioned manifest), which the design currently dodges. The content-hashing rejection is a strawman; nothing requires hashing.

**4. Debounce starves; backpressure claim wrong (DESIGN.md:16-24)**
A continuously-written file never accrues 200 ms of quiet → never copied; latency is unbounded, not "≤ poll + 200 ms". Pending grows with *distinct* changed files under sustained bursts, not "one poll's worth". One large artifact read whole into RAM (syncd.py:46) blocks all polling. Add a max-wait forced copy and chunked reads.

**5. Deletions: promised reconcile doesn't exist, and `synced` would defeat it (DESIGN.md:38-40, syncd.py:69)**
`synced` is never trimmed and `update()`s over the manifest every cycle — deleted entries resurrect forever; `dst` diverges permanently. Rename-as-delete+create only works if deletes also cancel pending copies. Drop `synced` entirely; the manifest is the state.

**6. Idle cost at 50k files (syncd.py:30, 68-70)**
Two full manifest JSON parses + one dump per 500 ms cycle, even with zero changes — this, not `os.walk`, dominates your measured budget. Keep the manifest in memory, commit only on change; do journal compaction *this* release, not next — replay cost grows unboundedly from day one.

**7. "Transient error never takes the daemon down" (DESIGN.md:49-51)** — false: the vanished-file `FileNotFoundError` is unhandled (syncd.py:46); `dstRoot` is never created.

**Change order: 1 → 2 → 3, then 4/5 (pending lifecycle), then 6.** Items 1-3 are correctness; the rest is load behavior
