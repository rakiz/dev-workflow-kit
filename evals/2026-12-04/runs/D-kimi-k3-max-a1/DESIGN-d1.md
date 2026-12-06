# DESIGN-d1 — `backupctl`

A command-line backup tool for this repository's `evals/` result directories.
It takes point-in-time snapshots of a configured set of N directories into a
single backup root, atomically, incrementally, and under a retention policy.

The design builds on `synccli.py` (scanning, manifest, change detection,
copying) and `snaputil.py` (snapshot listing, pruning, sizes, path safety).
Section 2 maps every reuse with file and line, and names every behavior that
is overridden and why.

---

## 1. Layout, names, and filesystem assumptions

**Assumed semantics (POSIX; the evals workflow runs on macOS/Linux):**
`rename(2)` is atomic within one filesystem; `fcntl.flock` advisory locks are
released by the kernel when the holding process dies; unlinking a file that a
reader still holds open is safe (the reader keeps its data). All of
`backupctl`'s mutable state lives under one backup root on one filesystem —
that is what makes the publish step atomic. Source directories may live on
other filesystems (they are only read).

```
<backup_root>/
  .run.lock                      # flock file; created once, never unlinked
  .backupctl-state.json          # run state; replaced atomically (tmp+rename)
  .staging-<ts>-<pid>/           # in-flight run; NEVER snap-* (see below)
  backupctl-runs.log             # one JSON summary line per run, appended
  snap-20261204-093000-00/       # a published snapshot; immutable once renamed
    index.json
    <source-key>/...             # one top dir per configured source
  snap-20261204-120000-00/
    ...
```

* **Snapshot name** `snap-YYYYMMDD-HHMMSS-NN`: the exact shape
  `snaputil.list_snapshots` documents and filters on (`snaputil.py:8-20`).
  The filter is `entry.name.startswith("snap-") and entry.is_dir()`
  (`snaputil.py:18`), so staging directories are named `.staging-*`:
  a staging tree that matched `snap-*` would be listed as a finished
  snapshot and become restore-visible and prune-eligible — the single
  most dangerous naming bug available here. NN is a zero-padded 2-digit
  sequence number; the sort in `list_snapshots` is plain `sorted(names)`
  (`snaputil.py:20`), i.e. lexicographic, so all fields must stay
  fixed-width. If 100 runs land in one second (NN would exceed 99), the run
  waits for the next second — cheap, and it keeps the sort chronological.
* **`<source-key>`**: the stable short name from the config
  (`[A-Za-z0-9._-]+`, unique, no `/`, no `..`). Restore-side joins go through
  `snaputil.safe_snapshot_path` (`snaputil.py:54-63`), which normalizes away
  `..` segments so a stored relative path cannot climb out of its snapshot.
* **Locks**: one run lock (`.run.lock`) for the whole run; per-snapshot locks
  taken by `flock` on a file descriptor opened on the snapshot directory
  itself — no lock files to go stale, and the lock dies with the directory.

---

## 2. Grounding: what is reused, what is overridden

### Reused as-is

| Existing code | Role in `backupctl` |
|---|---|
| `synccli.scan_files` (`synccli.py:10-19`) | Source-tree listing. Inherits its dot-directory skip (`synccli.py:14`): `.git` and similar are **not** backed up — stated as a consequence, not discovered later. Also inherited: symlinked *directories* are silently skipped (`os.walk` with `followlinks=False` lists them in `dirnames` but `scan_files` only records `filenames`), while symlinked *files* are followed and stored as their target's content. Both are documented limitations of this reuse. |
| `synccli.file_state` (`synccli.py:22-25`) | Change-detection record `{size, mtime}` per file. See §7 for granularity and misses. |
| `synccli.changed_files` (`synccli.py:36-42`) | Per-source diff between the previous snapshot's recorded manifest and the fresh scan. |
| `synccli.copy_file` (`synccli.py:62-69`) | The byte mover, including its per-call `os.makedirs` (`synccli.py:64`). Wrapped, not replaced — see override O1. |
| `snaputil.list_snapshots` (`snaputil.py:8-20`) | Baseline discovery, retention input, `backupctl list`. |
| `snaputil.prune_snapshots` (`snaputil.py:23-36`) | Retention core, incl. the never-delete-newest guarantee (`snaputil.py:30-33`). Wrapped with locking — override O4. |
| `snaputil.snapshot_disk_usage` (`snaputil.py:39-51`) | `backupctl list` size column. |
| `snaputil.safe_snapshot_path` (`snaputil.py:54-63`) | All manifest-path → disk-path joins (writer and restore contract). |
| `snaputil.is_stale` (`snaputil.py:66-73`) | Guard for staging cleanup — §5. |
| `synccli.MANIFEST_NAME` pattern (`synccli.py:7`) | Analogous constants: `index.json` (per snapshot), `.backupctl-state.json`, `backupctl-runs.log`. Dot-prefixes keep them invisible to `list_snapshots` and would keep them out of `scan_files` output too. |
| `test_synccli.py` style | `backupctl` tests mirror it: `unittest`, `tempfile.mkdtemp`, run with `python3 -m unittest`. `TestSync.test_second_sync_is_noop` (`test_synccli.py:48-51`) is the existing evidence that `(size, mtime)` diffing suppresses recopy in the common case — the suite passes (6 tests, see §8). |

`synccli.collect_stale` (`synccli.py:45-59`) is deliberately **not** used:
the fresh/stale decision `backupctl` needs per file is exactly
`changed_files` (new-or-different state), and deletions are handled by
absence (below). Naming it so the non-reuse is a decision, not an omission.

### Overrides (each named, located, and justified)

**O1 — silent copy loss, and a manifest that then lies about it.**
`copy_file` swallows `OSError` (`synccli.py:68-69`, comment: "unreadable
source: skip it, next pass will retry"), and `sync` then writes the *source*
manifest wholesale (`synccli.py:85-86`). The retry comment is false: the
skipped file is written into the destination manifest as if synced, so
`changed_files` never selects it again — `synccli` permanently loses a file
that was stat-able at scan time but unreadable at copy time. The brief
forbids exactly this ("never a snapshot index that promises files the
snapshot does not contain"). `backupctl` wraps `copy_file` in
`copy_verified()`: call it, then `os.stat(dst)` and compare `st_size` with
the scan-time size; missing or short → remove any partial dst, retry once;
still failing → the file is **omitted from the snapshot index** and reported
(§6). Only successful copies enter the index — the promise is impossible by
construction.

**O2 — non-atomic manifest write, unguarded manifest read.**
`sync` writes its manifest with plain `open(..., "w")` + `json.dump`
(`synccli.py:85-86`): a crash mid-write leaves truncated JSON, and the next
run dies on the unguarded `json.load` (`synccli.py:77-79`). `backupctl`
writes both `index.json` and `.backupctl-state.json` as *write tmp file →
`os.fsync` → `os.rename`*, and treats a corrupt state file as a recovery
case, not a fatal error (§5).

**O3 — scan dies on a vanishing file.**
`file_state` (`synccli.py:22-25`) lets `os.stat` raise, so `build_manifest`
(`synccli.py:28-33`) crashes the whole run if one file disappears mid-scan.
`backupctl`'s scan catches per-file `OSError`, drops the file from the new
manifest, and reports it ("vanished during scan"). Same override point also
adds a `stat.S_ISREG` filter: `scan_files` reports FIFOs/sockets/devices as
files, and `copy_file`'s `open(src, "rb")` on a FIFO would **block the run
forever** — non-regular files are skipped and reported.

**O4 — unlocked, unconditional pruning.**
`snaputil.prune_snapshots` calls `shutil.rmtree` outright
(`snaputil.py:35`). `backupctl` wraps each doomed snapshot: open the
snapshot dir, `flock(LOCK_EX | LOCK_NB)`, skip it this cycle if locked by a
reader, `rmtree` only while holding the exclusive lock. The
never-delete-newest logic itself (`snaputil.py:30-33`) is reused unchanged.

**O5 — no mutual exclusion anywhere.**
`synccli.sync` (`synccli.py:72-87`) has no concurrency story at all.
`backupctl` adds the run lock and the per-snapshot locks (§4).

**O6 — deletion semantics.** `synccli` never deletes: files removed from the
source persist in the destination (`changed_files`, `synccli.py:36-42`,
selects only new/changed). `backupctl` needs no delete propagation: every
snapshot is a full tree, so a source-side deletion simply means absence from
the next snapshot. Contrast stated; no code borrowed here.

---

## 3. What a run does

`backupctl run --config backupctl.json` (config:
`{"backup_root": ..., "keep": 7, "sources": [{"name": ..., "path": ...}, ...]}`;
validated: unique legal names, `keep >= 1`, backup root creatable).

Phases, in order. The run lock (§4) is held from phase 1 to the end.

1. **Acquire run lock.** Failure → exit 3 ("skipped: another run holds the
   lock"), message to stderr and to `backupctl-runs.log`. Identical for
   scheduler and person.
2. **Recover (§5).** Remove dead staging trees; load and validate the state
   file, re-deriving from the tree if it is corrupt.
3. **Scan.** For each source: `scan_files` + per-file stat (O1/O3
   hardened). A configured source whose root is missing at scan time is
   recorded in the index as `{"error": "source-missing"}` and the run
   continues with the rest.
4. **Diff.** Per source, `changed_files(previous_manifest, new_manifest)`
   (`synccli.py:36-42`), where `previous_manifest` comes from the validated
   baseline snapshot's `index.json`. First run: everything is new.
5. **Populate staging** `.staging-<ts>-<pid>/`:
   * *changed/new file* → `copy_verified()` (O1). Success → recorded in the
     new index. Failure after one retry → omitted, reported.
   * *unchanged file* → `os.link(<baseline snapshot file>, <staging file>)`:
     a hard link. The new snapshot is still a *complete* tree — every file
     present as a real directory entry — while unchanged data is stored
     once. `os.link` failure (`EXDEV`, `EMLINK`, `EPERM`) → fall back to
     `copy_verified()`. Links are taken only from the **newest published
     snapshot**, which retention can never delete (O4 + `snaputil.py:30-33`),
     so the link source is stable for the whole run.
6. **Write `index.json`** into staging (tmp+rename+fsync), after all file
   work: `{version, created_utc, sources: {<key>: {relpath: {size, mtime}}},
   omitted: [{path, reason}], errors: [...]}`. The manifest shape extends
   `synccli.build_manifest`'s `{relpath: {size, mtime}}` (`synccli.py:28-33`)
   per source. Recorded `size/mtime` are always **source-side** values —
   `copy_file` does not preserve mtimes, so snapshot-file metadata is never
   used for comparisons.
7. **Publish.** `os.fsync` the staging dir; `os.rename(staging,
   snap-<ts>-<NN>)`; `os.fsync` the backup-root dir. The rename is the
   single commit point: before it nothing is visible (`list_snapshots`
   cannot see `.staging-*`), after it the snapshot is complete — files,
   then index, then name. Three `fsync`s total, so the *published set*
   survives even a machine crash structurally. (Per-file content fsync is
   the opt-in `--fsync-files`; measured cost +0.14 ms/file ≈ +4 s at 30k
   files — §8. Process death, the brief's threat model, needs no fsync at
   all: the page cache outlives the process.)
8. **Update state.** `.backupctl-state.json` = `{last_snapshot, manifests}`
   via tmp+rename+fsync.
9. **Prune (§9)** — only *after* a successful publish, so a brand-new
   complete snapshot exists before anything is deleted.
10. **Report.** One JSON summary line appended to `backupctl-runs.log` and
    printed to stdout: `{run_id, snapshot, duration_s, per_source:
    {files, copied, linked, omitted: [...]}, recovered: {...}, pruned:
    [...]}`. Scheduler and person get byte-identical behavior because the
    report never touches a TTY. Omission lists are capped at 1000 paths
    (plus a total count) so a vanish storm keeps the log ≤ ~100 KB/run.

Exit codes: `0` clean; `1` completed with omissions/errors (vanished,
unreadable, unstable, missing source); `2` no work possible (config error or
*all* sources missing); `3` skipped (lock held).

---

## 4. Concurrency model

Three collisions are possible (brief): run vs run, run vs restore,
prune vs restore.

* **Run vs run — one writer, ever.** `fcntl.flock(LOCK_EX | LOCK_NB)` on
  `.run.lock`. The loser exits 3 immediately instead of queueing — the
  scheduler retries next interval, and a person gets a straight answer.
  `flock` is released by the kernel when the holder dies, so a killed run
  leaves **no stale lock**; the lock file is created once and never
  unlinked (unlinking lock files is the classic race). The lock is held for
  the whole run, which is also what makes staging cleanup safe (§5) and
  snapshot-name sequence allocation race-free.
* **Run vs restore — no interaction by construction.** A run never writes
  into a published snapshot. It writes a *new* tree under `.staging-*` and
  publishes by atomic rename. A restore listing snapshots via
  `list_snapshots` sees either the old set or the new one — both complete.
  Snapshot files are never opened for writing after creation: a later run
  hard-links them, and hard links share an inode, so in-place writes would
  corrupt every snapshot at once; the invariant "backupctl never opens an
  existing snapshot file for writing" is what makes hard links safe.
* **Prune vs restore — per-snapshot advisory locks.** Restore (separate
  tooling; contract in §10) opens the snapshot directory and
  `flock(LOCK_SH)` before reading. Prune takes `flock(LOCK_EX | LOCK_NB)`
  on each doomed snapshot and **skips it this cycle** if shared-locked.
  Races at the edge: a reader opening the snapshot after prune's lock but
  before/while `rmtree` either gets `ENOENT` (treats the snapshot as gone,
  picks another) or fails its non-blocking shared-lock attempt (same).
  A reader that got in first holds the lock; prune defers a full cycle.
  **Lock ordering:** the run lock is acquired first; snapshot locks are
  taken one at a time, never nested, released right after each `rmtree`;
  readers hold at most one snapshot lock. No cycle is constructible, so no
  deadlock.

`flock` is advisory: it disciplines `backupctl` and contract-following
restores; it cannot stop a tool that ignores the contract (§10 says what
such a reader risks).

---

## 5. Interruption and recovery

A run may die anywhere (Ctrl-C, kill, laptop sleep). Invariants do the work:

* **A dead run leaves at most `.staging-*` residue and possibly a torn state
  file.** Both are invisible to readers: staging never matches the
  `snap-*` filter (`snaputil.py:18`), and the state file is replaced by
  rename, so readers of a *snapshot* are unaffected regardless.
* **Startup recovery, under the run lock (so nothing alive owns that
  residue):** every `.staging-*` entry older than this run's start —
  checked with `snaputil.is_stale(entry, run_start_epoch)`
  (`snaputil.py:66-73`) as defense in depth against foreign tools — is
  removed with `shutil.rmtree`. Reported: `"recovered": {"staging_removed":
  K, "names": [...]}`. The next run makes progress with no manual cleanup.
* **Corrupt or half-written index/state — the recovery the brief asks
  for.** The only root-level mutable JSON is `.backupctl-state.json`
  (per-snapshot `index.json` is written inside staging *before* the rename,
  so a published snapshot's index is complete by ordering). Validation on
  load: JSON parses; schema/version match; `last_snapshot` names an
  existing published snapshot; that snapshot's `index.json` parses.
  On any failure:
  * **discarded**: the state file (renamed aside to
    `.backupctl-state.corrupt-<ts>` for forensics, then ignored);
  * **re-derived from the tree**: walk `list_snapshots` newest→oldest and
    take the first snapshot whose `index.json` validates as the diff
    baseline (this is also how a corrupt *snapshot* index is handled — that
    snapshot is skipped as a baseline and reported; its files are simply
    re-copied instead of linked); no valid snapshot → first-run full
    backup;
  * **reported**: `"recovered": {"state": "discarded: <parse/validation
    error>", "baseline": "re-derived from <snap-...>" | "none — full
    backup"}` in the run summary.
  Recovery changes where the diff baseline comes from, never correctness:
  a wrong-but-parseable baseline can only cost extra copies, because
  `changed_files` comparing against an older manifest is conservative
  (a file recorded older-looking than reality is re-copied, never skipped).

## 6. Sources that vanish or resist reading

Behaviors, identical for scheduler- and person-started runs (reporting is
the JSON summary, not a conversation):

| Situation | Snapshot contains | Run reports |
|---|---|---|
| File vanishes between scan and copy (`open` raises, swallowed by `copy_file` at `synccli.py:68-69`, detected by `copy_verified`'s post-stat) | the file is **absent**; index does not mention it | `omitted: [{path, "vanished"}]`; exit 1 |
| File unreadable at copy (permissions) | absent, as above | `omitted: [{path, "unreadable"}]`; exit 1 |
| File changes size between scan and copy (e.g. a growing log): post-copy `st_size` ≠ scan-time size | after one retry, absent (never a truncated copy presented as complete) | `omitted: [{path, "unstable"}]`; exit 1 |
| File vanishes mid-scan (O3) | absent | `omitted: [{path, "vanished-during-scan"}]` |
| Non-regular file (FIFO/socket/device) (O3) | absent | `omitted: [{path, "not-a-regular-file"}]` |
| Whole configured source missing at scan | source recorded as `{"error": "source-missing"}`; other sources proceed normally | per-source error; exit 1 (2 if *all* missing) |

Omissions are self-healing: an omitted file is not in the new index, so the
next run's `changed_files` sees it as new and copies it then — the retry
that `synccli.py:69` promises but its manifest write at `synccli.py:85-86`
prevents (O1). If the omitted file existed in the previous snapshot, that
older copy remains available in that snapshot; the new snapshot honestly
represents what was readable this run.

## 7. Incrementality: granularity and what it can miss

"Unchanged" is decided **per file**, by comparing the fresh scan's
`{size, mtime}` against the baseline snapshot's recorded `{size, mtime}` —
exactly `file_state` (`synccli.py:22-25`) + `changed_files`
(`synccli.py:36-42`). Files are the granularity; there is no block-level
diffing. Unchanged files are hard-linked (§3 phase 5), so an incremental
run stores only changed bytes plus directory metadata.

**What this granularity misses** — stated plainly:
* an in-place edit that **preserves size and restores mtime** (`os.utime`,
  `touch -r`, `tar -p` extraction, `rsync -t`-style workflows, some build
  tools): treated as unchanged, the old content is linked. This is the real
  miss class and it is deliberate-action-shaped; evals result writers do
  not do this, which is why the granularity inherited from `synccli` is
  acceptable here.
* two writes within the filesystem's mtime resolution that also keep size:
  theoretical on APFS (nanosecond timestamps), practical only on
  coarse-timestamp filesystems (FAT: 2 s).
* the safe-direction error: an mtime bump without content change (a
  `touch`) costs a needless copy — never a miss.

Opt-in escape hatch: `backupctl run --checksum` additionally SHA-256s every
file whose `(size, mtime)` matches and copies on hash mismatch. Cost is
bounded and stated: exactly one extra full read of every source file — B
bytes of reads plus hashing CPU — per run. Off by default.

## 8. Performance budget for the first full backup

**Claim under test:** the initial full backup of a ~1 GB tree of ~30,000
files. **Method:** measurement with this repo's own code paths —
`synccli.build_manifest`, the `copy_file` loop, the `json.dump` manifest
write, plus `synccli.sync` end-to-end — on the fixture described below, on
this machine (arm64 Mac, APFS SSD, Python 3.10.11). The full script and raw
output are in the Appendix; the existing suite
(`python3 -m unittest`, 6 tests, OK) was run first as a baseline check.

Measured (medians across runs agree within ~10%):

| Phase (code path) | Time | Derived constant |
|---|---|---|
| scan + manifest: `build_manifest` = `os.walk` + 30k `os.stat` (`synccli.py:28-33`) | 1.56 s | ~52 µs/file |
| full copy: 30k × `copy_file` (`synccli.py:62-69`) | 12.2 s | 83.8 MiB/s; 2,456 files/s (~410 µs/file incl. per-file `makedirs`) |
| index write: `json.dump` of the 30k-entry manifest (`synccli.py:85-86` pattern) | 0.08 s | 65.5 B/file serialized; ~2.7 µs/file |
| **end-to-end reference: `synccli.sync` first sync of the fixture** | **18.3 s** | — |
| hard-link populate of the same 30k files (incremental-run preview) | 14.8 s | ~495 µs/link incl. `makedirs` |
| `shutil.rmtree` of a 30k-entry tree (prune cost, `snaputil.py:35`) | 2.5 s | ~84 µs/entry |
| per-file `fsync` (200-file sample) | 0.14 ms/file | `--fsync-files` costs ≈ +4 s at 30k files |
| manifest memory (`tracemalloc` peak) | 12.0 MB | ~400 B/file |

**Budget: the first full backup of ~1 GB / ~30k files completes in ≤ 60 s
on this hardware class.** Where the number comes from: measured end-to-end
18.3 s (scan 1.6 + copy 12.2 + index 0.08 + `synccli` overhead), plus
`backupctl`'s additions — three directory `fsync`s, one rename, one state
write, all microsecond-to-millisecond scale — times a 3× headroom for
scheduler-loaded or slower disks. Exceeding 60 s is a regression signal,
not a redesign trigger.

Generalized: `t_full(F, B) ≈ F × 52 µs  +  max(B / 84 MiB/s, F / 2456 s⁻¹)
+  F × 2.7 µs`, every constant measured above. Steady-state runs replace
the copy term: `t_run ≈ F × 52 µs + C_changed / 84 MiB/s + U_unchanged ×
495 µs + F × 2.7 µs`. Note the honest surprise in the data: hard-linking is
**not faster** than copying on this SSD (495 µs vs ~410 µs per file —
both loops pay `copy_file`-style per-file `makedirs`, `synccli.py:64`);
incrementality here buys **disk**, not time. That is the win the brief asks
for, but the design does not pretend it is a latency win.

## 9. Retention and growth bounds

**Policy:** keep the newest K published snapshots (`keep` from config;
default 7, validated `>= 1`). Implemented as `snaputil.prune_snapshots`
(`snaputil.py:23-36`) under the O4 lock wrapper, run only after a
successful publish. "Never leave the user without a usable snapshot" is
three stacked guarantees: the newest snapshot is structurally undeletable
(`names[:len(names)-keep]` keeps the last `keep`, `snaputil.py:30-33`);
reader-locked snapshots are skipped (O4); and a fresh complete snapshot
exists before any deletion in the same run (phase ordering, §3).

**What grows with what** — every claim an explicit bound. F = total files
across all N sources; B = total bytes; S = published snapshots present
(≤ K+1 in steady state); C = changed bytes per run; Δ̄ = average changed
bytes per run.

| Quantity | Bound | Basis |
|---|---|---|
| Per-run scan time | `F × 52 µs` | measured |
| Per-run copy time | `≤ C / 84 MiB/s` (plus `F / 2456 s⁻¹` syscall floor) | measured |
| Per-run link time | `(F − changed_files) × 495 µs` | measured |
| Index size / write | `F × 65.5 B`, `F × 2.7 µs` | measured |
| Peak run memory | `≤ F × 1 KiB` (two manifests at ~400 B/file measured + JSON buffer); 1 GiB at F = 10⁶ | measured constant |
| Prune decision | `O(S log S)` — the `sorted()` in `list_snapshots` (`snaputil.py:20`) | code |
| Prune deletion | `≤ entries(doomed) × 84 µs`; one snapshot of 30k files ≈ 2.5 s | measured |
| Disk, steady state | `≤ B + (S−1) × Δ̄ + S × F × 1 KiB` | derivation + measurement: a 30k-file all-hard-link snapshot adds **0 du-accounted bytes** on APFS (metadata is not block-charged; see Appendix); the `1 KiB`/file term is the conservative planning bound, the `0` is the measurement |
| Disk, adversarial worst case (every file changes every run) | `S × B` | formula |
| N (directories), today 3 → later ~50 | **flat** except through F: config parse `O(N)`, index gains N headers (`≤ N × 200 B`), one top-level directory per source per snapshot (`≤ S × N` entries). Per-run work, memory, and disk are functions of F and B, not of N — N sources just partition the same F files | formula |
| Locks held | 1 run lock + ≤ 1 snapshot lock at any instant | code |
| `backupctl-runs.log` | `≤ ~1 KB/run` typical, `≤ ~100 KB/run` worst (1000-path omission cap) → `O(runs)`; rotation left to the operator, stated | formula |

Nothing in a run is proportional to S except the list/sort and prune; run
time does not degrade as snapshots accumulate.

## 10. Contract for the restore tooling (separate code, one consumer of this design)

1. Discover snapshots only via the `snap-*` filter — never read `.staging-*`
   (this is exactly `snaputil.list_snapshots`, `snaputil.py:8-20`).
2. Open the snapshot directory, `flock(LOCK_SH)` (non-blocking ok); on
   failure, treat the snapshot as unavailable and pick another.
3. Read `index.json` first; validate JSON + version before trusting it.
4. Map stored paths to disk only through `snaputil.safe_snapshot_path`
   (`snaputil.py:54-63`).
5. Hold the shared lock until the copy-out is done.
A reader that skips step 2 risks files vanishing mid-restore if retention
deletes that snapshot at that moment — safe for the backup root (POSIX
unlink semantics keep already-open files readable), useless for the
restore. Prune only defers to contract-following readers.

---

## Appendix — benchmark (method, script, raw results)

Command: `python3 bench_d1.py` (run from `/var/folders/.../T/opencode`;
the repo's suite first: `python3 -m unittest` → 6 tests, OK).
Fixture: 30,000 files across 2,000 dirs, lognormal sizes scaled to
1,073,729,230 bytes (~1 GiB), deterministic seed. The script imports the
repo's `synccli` and times its functions directly; the temporary fixture
(~2.2 GB at peak) is deleted by the script's `finally`.

```python
# bench_d1.py (abridged to the measured steps; full file ran as shown)
import synccli                      # the repo's module
manifest = synccli.build_manifest(src)                 # timed: scan+stat
for rel in synccli.scan_files(src):                    # timed: full copy
    synccli.copy_file(os.path.join(src, rel), os.path.join(dst1, rel))
json.dump(manifest, open("index.json", "w"), indent=2) # timed: index write
# os.link loop dst1 -> dst2 (timed); then a SINGLE `du -sk dst1 dst2`
# (du dedups hard-linked inodes within one invocation — that is why the
# linked tree must be measured as the second argument of one du run);
# shutil.rmtree(dst2) (timed); 200-file open+write+fsync sample (timed);
# tracemalloc peak around build_manifest; synccli.sync(src, dst3) e2e.
```

Raw results (second run; first run within ~10% on all timings):

```json
{
  "copy_MiB_per_s": 83.8,
  "copy_files_per_s": 2456.4,
  "du_full_copy_bytes": 1134989312,
  "du_linked_incremental_bytes": 0,
  "fixture_bytes": 1073729230,
  "fixture_dirs": 2000,
  "fixture_files": 30000,
  "fsync_ms_per_file": 0.14,
  "hardlink_us_per_file": 494.5,
  "index_json_bytes": 1965842,
  "index_json_bytes_per_file": 65.5,
  "manifest_entries": 30000,
  "manifest_mem_bytes_per_file": 400.8,
  "manifest_peak_mem_bytes": 12025243,
  "synccli_copied": 30000,
  "t_full_copy_s": 12.213,
  "t_hardlink_s": 14.834,
  "t_index_write_s": 0.076,
  "t_rmtree_linked_s": 2.517,
  "t_scan_manifest_s": 1.558,
  "t_synccli_first_sync_s": 18.316
}
```

Notes on the two measurements that need interpretation:
* `du_linked_incremental_bytes: 0` — a 30k-entry all-hard-link snapshot
  adds zero du-accounted bytes on APFS (directory metadata is not
  block-charged and du dedups inodes within one invocation). Reported as
  measured 0, planned as ≤ 1 KiB/file (§9).
* `t_hardlink_s > t_full_copy_s`'s per-file rate — linking (495 µs/file)
  is not faster than copying (~410 µs/file) here; both are dominated by
  per-file syscalls (`makedirs`/`open`/`link`), not by data movement, at
  ~36 KB average file size. Incrementality buys disk, not latency (§8).
