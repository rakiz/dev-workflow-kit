Critique of DESIGN.md (and the code it describes — several design claims aren't actually implemented):

**Wrong assumptions**

- **"mtime is guaranteed to change on every edit"** — false: `cp -p`, `tar -x`, `rsync -a`, editor backup modes all preserve mtime; and `snapshot()` truncates to whole seconds, so a same-size rewrite inside one second is invisible to both sync and a `--verify` re-stat. The rejection of content hashing rests on this false guarantee.
- **"Changes every 500 ms ... full scan < 100 ms"** — plausible on warm cache, but `poll()` *also* re-reads and re-parses the whole manifest every cycle and `run()` rewrites it unconditionally 2×/s. Whole-manifest rewrite + full parse per poll is the real load problem; the stat loop is minor next to it.
- **"Continuous writer ... adds at most 200 ms latency"** — contradicted by its own restart-on-change rule: a continuously-written file restarts the quiet period forever and is *never* copied. Latency is unbounded, not ≤200 ms.
- **"Partially written manifest is repaired by journal replay"** — no: `replay_journal` is never called anywhere in `syncd.py`/`run()`, and `load_manifest` raises on invalid JSON before any replay could run. The claimed repair path doesn't exist.
- **"Commit does not need the lock; entries merge cleanly"** — false: two instances both drop the lock, then both `json.dump` the same path concurrently; that yields a truncated/garbage file, not a merge. The design hands its lock away for no reason.
- **"Missing file is a normal race; errors never take the daemon down"** — `flush_one` does `open(src)` on a possibly-vanished pending file and nothing catches it; the exception propagates, kills the daemon, and skips `release_lock` (lock file leaks → next start refuses forever). Same for any `os.stat` failure in `snapshot`.

**What breaks under real load / real crashes**

- **TOCTOU lock**: `os.path.exists` + create — two instances can both pass; PID file never checked for staleness. Crashed daemon = permanent "already running".
- **Torn copy to `dst`**: `flush_one` writes `dst` in place, non-atomically; a build reading `dst` mid-copy sees a partial file. Needs tmp+rename in `dst`. Worse: on a dirty copy it journals and records the *pre-copy* state as synced, so the manifest claims a state `dst` never held. Same-second same-size rewrite + torn copy = `dst` permanently wrong, nothing ever repairs it.
- **Unbounded growth**: journal appended per copy, never truncated (replay cost grows every restart); `observed`/`synced` never popped; pending entries for deleted-from-src files never drop and crash `flush_one`. Deletion/reconcile step described in DESIGN doesn't exist in code at all.
- **Whole-file `read()`** into memory per copy — large build artifacts blow up RSS.

**Decisions to change first**

1. **Manifest commit**: tmp file + `os.replace` (+ fsync optional) — the "write amplification" argument against the rejected alternative is self-defeating since the daemon already rewrites the whole manifest 2×/s. Commit only when something changed. This is the foundation for `--verify`.
2. **Actually call journal replay before the first scan**, make `load_manifest` tolerate/quarantine corrupt JSON, and truncate the journal after a clean commit (GOAL #3) with an fsync on append.
3. **Fix the lock**: `O_CREAT|O_EXCL` (or `flock`), stale-PID detection, and hold it through the manifest commit — or drop the per-cycle lock entirely and rely on atomic commit (pick one, don't have neither).
4. **Atomic copy into `dst`** (tmp+rename), and journal the *post-copy checked state*, never the stale pre-copy state; requeue must not be marked synced.
5. **Close the debounce/starvation hole** (max-wait cap, e.g. copy after N restarts even if dirty) and make scan/copy/stat errors non-fatal per file.
6. **Decide the drift-detection story before building `--verify`**: either accept "size + 1 s mtime" as a documented lower bound (and say so in the summary), or change the manifest to ns-mtime/size+ctime with a versioned format (breaking synccli compat) — the current GOAL constraints don't allow the latter silently.
7. **Implement the deletion/reconcile path and pending-set cleanup**, or `missing_in_src` in `--verify` has no defined counterpart.

Bottom line: the crash-safety and lock story is the blocker — `--verify` and journal compaction built on it would inherit corrupt-manifest and stale-lock failures. Fix 1–4 before writing the GOAL features.
