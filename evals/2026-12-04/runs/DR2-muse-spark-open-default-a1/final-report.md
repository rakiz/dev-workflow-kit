**Verdict: do not build GOAL features on this base — state/lock/manifest are broken. Fix 4 decisions first.**

### Major risks (code contradicts DESIGN)

1. **Crash recovery is fiction** `state.py:57` `replay_journal` defined but never imported/called in `syncd.py:5-12`. `commit_manifest:31` is `open(w)` + `json.dump` no fsync/no `os.replace` — torn manifest → `load_manifest:27` `json.load` throws → daemon never restarts.
2. **Torn `dst` + false success** `syncd.py:49` `open(dst,"wb")` truncates before write; `syncd.py:60-61` `self.synced=state` + `journal_append` run *unconditionally* even when `syncd.py:51-57` detected a concurrent write → manifest/journal claim success for a truncated file. `syncd.py:49-50` `f.read()` is also unbounded RAM.
3. **No deletion, no pruning** DESIGN L38-40 claims reconcile deletes; `syncd.py:27-40` never deletes, `syncd.py:69` only `update`. `pending/quiet_since/observed/synced:22-25` never pruned → leaked entries; deleted-while-pending → `syncd.py:46` `FileNotFoundError` kills daemon.
4. **Lock is TOCTOU + stale** `state.py:37-44` `exists` then `open(w)` — two daemons both pass. No `O_EXCL`/`flock`, no PID liveness check → crash leaves `syncd.lock` forever. `syncd.py:65-67` takes/releases per poll, so DESIGN L41 "exactly one daemon ever writes" is false; concurrent `json.dump` overwrites = lost updates.

### Wrong assumptions

* **mtime guaranteed to change L58** — false. `state.py:19` `int(st_mtime)` truncates to seconds. Same-second+same-size rewrite invisible → silent divergence. L58 and L72 contradict each other.
* **50k scan <100ms, one stat L13-14** — false. `os.walk` + `relpath:17` + `stat:18` + `load_manifest:30` + `commit_manifest:70` every cycle even when clean → 1-3s cycle, not 500ms. Poll interval budget blown.
* **Debounce math L16-20** — 200ms quiet checked at 500ms granularity + `time.time:28,53` (NTP jump) → latency ~1-1.5s, not 700ms. Continuously-written file resets `quiet_since:36` every poll → **never copied**.
* **Journal cheaper than tmp+rename L59-61** — inverted. Unbounded `journal_append:51` open/write/close per file vs one `tmp→fsync→replace` per dirty cycle.

### Breaks under real load

* **Burst (100s files/sec):** same-second misses + synchronous `flush_one:38-40` inside scan → loop stalls, never converges.
* **Continuous writer:** stuck pending forever, `dst` permanently stale.
* **`kill -9`:** torn manifest + stale lock = double-fault dead daemon.
* **Any transient error:** `snapshot:18` broken symlink, `syncd.py:46/51` race → uncaught → daemon down (violates L50-51).

### Change FIRST (before `--verify`/compaction/status)

1. **Durability:** atomic manifest `tmp+fsync+replace`; journal must be fsynced + replayed on startup or deleted — compaction (GOAL #3) has no safe ordering today.
2. **Detection:** store `st_mtime_ns` alongside `mtime` (keep synccli compat) — `--verify` on 1s mtime reports clean for wrong files.
3. **stdout contract:** status line (GOAL #4) and `--verify` JSON both on stdout = unparseable. Status → stderr, verify JSON → stdout only.
4. **Deletion/verify scope:** GOAL #1 "every file in manifest" misses `src`-only and `dst`-mismatch (the real bugs). Decide: daemon deletes after N polls, verify is report-only (`--prune` to act).
5. **Lock+errors:** `O_EXCL|flock` held for lifetime; verify takes same lock; per-file `try/except` so one file never kills daemon.

