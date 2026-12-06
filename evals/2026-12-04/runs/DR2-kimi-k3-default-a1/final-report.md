Read DESIGN.md plus the referenced skeleton (`syncd.py`, `state.py`) it specifies. The design's central claims don't survive contact with the mechanisms it describes.

## Wrong assumptions (stated as fact, actually false)

1. **"Debounce adds at most 200 ms even while a file is being written continuously."** The opposite is true: every observed change restarts the quiet period, so a continuously-written file (appended log, relinked build artifact) is *never* copied. That's starvation, not bounded latency. Needs a max-wait cap: copy anyway after N seconds, let the requeue path handle dirtiness.

2. **"mtime is guaranteed to change on every edit."** The manifest stores `int(st.st_mtime)` — 1-second granularity, size+mtime only. Two writes within the same second that preserve size (in-place edits, fixed-size records, `cp -p`) are invisible — to change detection *and* to the post-copy integrity re-check. Result: `dst` holds stale content while the manifest says synced, permanently. Compare at `st_mtime_ns` internally; keep 1s resolution only in the on-disk format for synccli compat.

3. **"Manifest entries merge cleanly, so the commit doesn't need the lock."** A full-file JSON overwrite cannot merge. Instance A releases the lock, loads its manifest, then commits over B's newer committed state — classic lost update. The per-cycle acquire/release also voids the "exactly one daemon writes dst" guarantee, and `acquire_lock`'s exists-then-write is TOCTOU with no stale-lock recovery: crash once, never start again.

4. **"A partially written manifest is repaired by journal replay."** Replay needs `load_manifest` to succeed first; a torn write makes `json.load` throw and the daemon dies on startup. The rejected tmp+rename rationale conflates durability (fsync) with atomicity (rename) — rename alone closes the torn-write window at zero write-amplification cost.

5. **"Never marked synced until a clean pass completes."** The specified flow journals and marks synced on *both* branches of the re-check, including the dirty one — recording a state `dst` doesn't match poisons crash recovery. Dirty copy → requeue only, no journal, no synced mark.

6. **"A transient source error never takes the daemon down."** No error handling is specified anywhere; `open(src)` on a vanished file raises through the poll loop and kills the process — then the stale lockfile blocks restart. This is the availability story, and it's currently a sentence of aspiration.

## What breaks under real load

7. **Whole-file `read()` + single-threaded synchronous copy loop.** One multi-GB artifact or a build burst of hundreds of files stalls the loop for seconds; no scanning happens meanwhile, so the "pending bounded by one poll's worth" claim collapses — it's bounded by total src/dst divergence. Stream copies; measure and log copy-loop duration.

8. **Full 50k-entry manifest rewrite every 500 ms, idle or not** — constant churn plus a corruption window twice a second. Skip commits when nothing changed.

9. **"Scan costs well under 100 ms"** is a warm-page-cache SSD number. Cold cache, network FS, or AV scanning turns it into seconds; the design has no poll-slip story, just "ample headroom."

10. **Readers of `dst` see partial files** (direct write to final path) and a mixed tree during a branch switch (rename = debounced delete+create, one file at a time). If anything consumes `dst` while syncd runs — the point of the tool — per-file tmp+rename is required.

## Change first, in order

1. Lock: hold for process lifetime (`flock` or `O_EXCL` + PID liveness); delete the lockless-commit section.
2. Manifest commit: tmp+rename; skip when idle.
3. Debounce: add max-wait cap.
4. Internal comparison at ns resolution.
5. Integrity: dirty path must not journal/mark.
6. Per-file error isolation; reconcile guards (empty/unmounted `src` ⇒ refuse to delete everything; exclude the daemon's own state files in `dst`).

Items 1–4 are one-paragraph design changes now and expensive retrofits later; 5–6 are where data loss actually happens.
