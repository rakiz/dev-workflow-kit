Read it. The doc's confidence rests on several claims that are false as stated.

## Wrong assumptions (correctness bugs)

- **Whole-second mtime + "mtime is guaranteed to change on every edit"** — two edits within the same second at the same size are silently missed; `dst` diverges and *never self-heals* (manifest says synced). Also false literally: `cp -p`, `git checkout`, rsync-style tools set mtimes arbitrarily. Fix is free: store `st_mtime_ns`. The hashing rejection rationale collapses.
- **Lock scope** — "exactly one daemon writes into `dst`" contradicts releasing the lock before the manifest commit and letting a second instance "merge cleanly." Two processes appending to one manifest path = last-writer-wins, lost entries, spurious re-copies/missed deletions. Hold an `flock` on the lockfile for the *process lifetime*; PID-file checks alone are stale/racy (SIGKILL, PID reuse).
- **Journal repairs a torn manifest** — it can't. The journal holds copies *since the last commit*, not the base state; a half-written manifest means the full pre-crash state is gone. tmp+fsync+rename once per cycle (a tiny file) is the standard fix; "double write amplification" on a manifest is negligible. Also unspecified: journal fsync policy and truncation/checkpoint — an append-only journal grows forever.
- **Debounce latency claim is self-contradictory** — a continuously written file *never* gets copied (quiet period keeps resetting); latency is unbounded, not "200ms." Needs a max-wait cap. And quiet is only observable at poll granularity (500ms), so the 200ms guarantee is weaker than stated.

## What breaks under real load

- **Copy atomicity into `dst`** — the re-stat only detects *source* changes mid-copy. A crash or ENOSPC mid-copy leaves a truncated file in `dst` that a build will consume. tmp-file+rename per destination file matters more than for the manifest, yet it's only considered (and rejected) for the manifest.
- **"Pending set bounded by one poll's worth of changes"** — false: debounced files persist across polls, continuous writers sit there permanently. Harmless at this size, but the stated invariant is wrong, so no real backpressure mechanism exists or is needed — say so.
- **Persistent errors unhandled** — EACCES, ENOSPC, read-only `dst`: no backoff, no quarantine, no surfacing. "Retries next poll" on a permanently failing file = hot error loop every 500ms forever.
- **100ms scan assumption** — true on a warm local SSD; false on cold cache, network mounts, or under IO pressure. 50k stats every 500ms forever is also ~10–20% of a core + constant wakeups: battery/thermal cost on a laptop is the real argument for watchers, not scan throughput. The rejection rationale answers the wrong question.
- **Observability** — pending *count* doesn't detect falling-behind; oldest-pending-file *age* does. No timestamps, no rotation, stdout-only.

## Change first, in order

1. `st_mtime_ns` in the manifest (kills the silent-divergence hole).
2. Lifetime `flock`; delete the "merge cleanly" paragraph.
3. Atomic manifest commit (tmp+rename) + defined journal fsync/truncation.
4. Debounce max-wait cap.
5. Atomic per-file install into `dst`.
6. Error policy: backoff + quarantine + oldest-pending-age metric.

Items 1–3 are one-line design changes now and painful retrofits later; 4–6 can ship as follow-ups but should be in the doc before code exists.
