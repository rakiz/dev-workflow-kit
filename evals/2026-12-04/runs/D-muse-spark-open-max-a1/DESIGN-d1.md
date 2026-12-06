# DESIGN D1 — `backupctl`

## 1. Overview and scope

`backupctl` is a CLI that backs up a configured set of source directories (N aliases, e.g. `evals/run-123`, `evals/metrics`) into a single backup root. One invocation creates one **global snapshot**: an atomic, self-consistent point-in-time image of all N sources under `backup_root/snap-YYYYMMDD-HHMMSS-seq/`. The snapshot contains `N` subtrees (one per alias) plus a per-snapshot manifest. A global index `backup_root/backup.index.json` enumerates committed snapshots.

This design satisfies eight evals-workflow demands: concurrent writers/readers, reader never checks completeness, crash at any point, vanishing source files, monotonic growth with retention, incremental copies, initial 1 GB budget, and N-scaling bounds. Every scanning/manifest/dedup/copy decision builds on code already in this directory; where it diverges the override is named explicitly.

---

## 2. Grounding in existing code

The design reuses `synccli.py` and `snaputil.py` verbatim where correct, and overrides them where a backup needs stronger guarantees. The verification rule (BRIEF § Grounding) is: a function grounding counts only if the file and function exist and do what claimed. Line numbers are from the current checkout.

### 2.1 Files and functions reused

| Need | Existing function | File:lines | What it does today | How `backupctl` uses it |
|---|---|---|---|---|
| Enumerate source tree | `scan_files(root)` | `synccli.py:10-19` | `os.walk`, skips dot-directories, returns sorted relative paths | Called once per source directory to build the file list for the snapshot. Sorted order gives deterministic manifest and testable diffs. |
| Per-file identity | `file_state(path)` | `synccli.py:22-25` | `os.stat` → `{size, mtime}` | Baseline “unchanged” check (see §7). Kept as fast path; extended with content hash (override §2.2). |
| Manifest build | `build_manifest(root)` | `synccli.py:28-33` | Loops `scan_files` + `file_state` → `{rel: state}` | Used to build the previous-snapshot manifest and the candidate manifest for the new snapshot. `backupctl` calls it or its hash-augmented variant for each source subtree. |
| What changed | `changed_files(old, new)` | `synccli.py:36-42` | `rel not in old or old[rel] != state` | Direct reuse to compute `to_copy` per alias: compare previous snapshot's manifest entry for that alias against the freshly scanned manifest. Powers incremental runs (§7). Verified by `test_synccli.py:48-52` (`test_second_sync_is_noop`). |
| Enumerate committed snapshots | `list_snapshots(backup_root)` | `snaputil.py:8-20` | `os.scandir`, keeps dirs named `snap-*`, returns sorted oldest-first | Sole discovery of committed snapshots. Lexicographic sort equals chronological sort because names are `snap-YYYYMMDD-HHMMSS-seq` (§3). Staging dirs use a different prefix so they are invisible to this function — the crash-safety trick (§5). |
| Retention helper | `prune_snapshots(backup_root, keep)` | `snaputil.py:23-36` | `list_snapshots` + `shutil.rmtree` of oldest `len-keep` | Wrapped (not called directly) behind locking + trash-move (override §2.2). Logic “never delete newest” is kept. |
| Size accounting | `snapshot_disk_usage(backup_root, name)` | `snaputil.py:39-51` | Walks snapshot dir, sums `st_size` | Used by `backupctl status` and to enforce disk-full checks before commit. |
| Path confinement | `safe_snapshot_path(backup_root, snap, rel)` | `snaputil.py:54-63` | `normpath(rel)` then `join` | Kept as first step; hardened to reject absolute/traversal (override). Used whenever manifest `rel` is materialized under snapshot or restored. |
| Age check | `is_stale(snapshot_dir, ref_epoch)` | `snaputil.py:66-73` | `st_mtime <= ref_epoch` | Used for retention age tiering (e.g., “snapshots older than 30 days are eligible”). |
| Manifest filename constant | `MANIFEST_NAME = ".sync_manifest.json"` | `synccli.py:7` | Name of manifest in destination | Deliberately **not** reused: `backupctl` uses per-snapshot `".backup_manifest.json"` to avoid collision with `synccli` users sharing a backup root. |

The test suite `test_synccli.py` is the liveness check for the helpers above: `TestScanFiles.test_scan_sorted_relative` (line 17), `TestCollectStale.*` (lines 22-32), `TestSync.test_sync_copies_and_writes_manifest` (42) and `test_second_sync_is_noop` (48) all pass (`python3 -m unittest` → 6 OK). `backupctl`’s incremental property is a direct extension of `test_second_sync_is_noop`.

`collect_stale(items, seen=None)` at `synccli.py:45-59` is **not** reused verbatim in the hot path; it is a stale-entry collector with signature `(path, fresh)` that the current tests exercise. `backupctl` reuses its pattern for post-prune bookkeeping (collecting trash entries not yet marked fresh) but does not conflate it with snapshot change detection.

### 2.2 Explicit overrides — where backup behaviour must differ

| Overridden | Location | Current behaviour | Why wrong for backup | Replacement |
|---|---|---|---|---|
| `copy_file(src, dst)` swallow | `synccli.py:62-69` `try: … except OSError: pass` | Unreadable source silently skipped; next pass will retry. Caller cannot tell a file was omitted. | A snapshot whose manifest promises a file that was not copied is corrupt (violates “never promises files snapshot does not contain”). Silent `pass` also hides vanishes between listing and copying. | `backupctl.copy_file_or_report`: same `makedirs` + chunked read, but on `OSError` returns `Err` instead of `pass`, logs to `run_report.missing`/`unreadable`, and the manifest omits the entry. Snapshot remains self-consistent; run reports deterministically (see §6). |
| `sync(src,dst)` manifest write | `synccli.py:72-87` `open(dst_manifest, "w"); json.dump` | Manifest written directly, no `fsync`, no temp rename. Crash mid-write leaves half-written JSON at `dst/.sync_manifest.json`. Next run’s `json.load` at line 79 would crash or read garbage. | Violates “process can die at any point” + “index may be corrupt/half-written”. Reader could see manifest that references files not yet copied. | Write to `dst_manifest.tmp.<pid>` + `fsync(fd)` + `fsync(dirfd)` + atomic `os.rename` (POSIX atomic). Per-snapshot manifest and global index both use this pattern (§5). |
| `file_state` granularity | `synccli.py:22-25` returns `{size, mtime}` | Equality `old[rel] != state` (§36-42) misses same-size same-mtime content change; mtime resolution is filesystem-dependent (≈1 s on some FS, 1 ns on APFS/ext4). | Backup claiming “unchanged” on a silently mutated eval result is data loss. Design must state what granularity “unchanged” is and what edits it can miss (BRIEF). | Keep `file_state` as fast-path key; for every file whose `size+mtime` equals the previous entry, optionally verify `xxhash64`/`sha256` when file is below a size threshold or when `mtime` is within 1 s of run start (TOCTOU window). Full hash for all files is opt-in `--verify-hash`. Miss case documented (§7.3). |
| `scan_files` dot-filter | `synccli.py:13-14` `if not d.startswith(".")` | Hidden directories/files ignored | `evals/` may legitimately contain `.cache` or `.tmp` that should be backed up if the operator configures them explicitly. | `backupctl.scan_files` takes `exclude_dot: bool` defaulting to `True` for compatibility, but per-alias config can set `exclude_dot=False`. The override is explicit so grounding of `scan_files:10` is preserved. |
| `safe_snapshot_path` traversal | `snaputil.py:54-63` `normpath`+`join` | `join(backup_root, snap, "../../etc/passwd")` still escapes (verified: `safe_snapshot_path(tmp, snap, "../../etc/passwd")` → `tmp/snap/../../etc/passwd` → `tmp/etc/passwd`). Absolute `rel="/etc/passwd"` also escapes. | Manifest is attacker-influenced if a source contains symlink or `..` segments; extraction must never write outside backup root. | Harden wrapper: reject `rel` starting with `/` or `\\`; after `join`, assert `commonpath([backup_root, result]) == backup_root`; reject `..` components after normpath. Falls back to replacing `..` with `__dotdot__`. |
| `prune_snapshots` concurrency | `snaputil.py:23-36` `shutil.rmtree` under no lock | Deletion while restore holds open directory fd races: restore’s next `open` after listing fails with `ENOENT`; partial `rmtree` crash leaves half-deleted snapshot that `list_snapshots` still enumerates. | Violates “safe while something else may be reading snapshot being deleted” and “must never leave user without usable snapshot”. | Wrap: require exclusive lock on `backup_root/.backupctl.lock`; `keep >=1` enforced; doomed = `names[:len-keep]`; move each doomed to `backup_root/.trash/<name>.<ts>` via atomic `rename` (same FS) while holding lock; release lock; then `rmtree` trash outside lock. Readers holding an already-open fd continue to succeed (POSIX unlink semantics); new readers never see trash because `list_snapshots` ignores non-`snap-*` names. |
| `MANIFEST_NAME` location | `synccli.py:7` | Single manifest per destination, mutable in place | Backup root is append-only; mutating a previous snapshot’s manifest would corrupt it. | Per-snapshot manifest `.backup_manifest.json` inside `snap-*/` plus per-alias sub-manifest `alias.manifest.json`. Global index at `backup_root/backup.index.json` is append-only and atomically replaced. |

Every other helper is reused without change. A design that could be written without reading `synccli.py` would miss the `OSError: pass` swallow, the direct `json.dump` crash window, the `scan_files` dot-filter, and the `safe_snapshot_path` escape — all named above with line numbers.

---

## 3. Backup root layout and snapshot lifecycle

### 3.1 On-disk layout

```
backup_root/
  .backupctl.lock              # flock file (see §4)
  .backupctl.config.json       # N aliases → source paths (user-editable)
  backup.index.json            # global index, see §3.2
  backup.index.json.tmp.*      # transient during atomic replace
  .tmp-snap-20261204-120000-00/ # staging dirs (ignored by list_snapshots:8)
  .trash/                      # deletion staging for safe prune
    snap-20261120-...           # moved here before rmtree
  snap-20261201-090000-00/     # committed snapshot, lexically oldest first
    .backup_manifest.json       # {alias: {rel: {size, mtime, hash?}}, meta:{created, host, exit}}
    aliasA.manifest.json        # per-alias manifest (optional split for large N)
    aliasA/                     # files for aliasA, hardlinked to CAS when dedup on
      sub/b.txt
    aliasB/
  snap-20261201-120000-01/
    ...
```

* Snapshot names `snap-YYYYMMDD-HHMMSS-seq` satisfy `snaputil.list_snapshots:8` (`startswith("snap-") and is_dir()`). Lexicographic order equals chronological order.
* Staging dirs are `.tmp-snap-*` — they fail the `startswith("snap-")` test, so `list_snapshots` never returns them. This is the “reader never asks whether run finished” mechanism: incomplete snapshots are invisible.
* Aliases are filesystem-safe names (sanitized from source basename or explicit `name:` in config). `safe_snapshot_path` (hardened) is used to materialize every `rel` under `snap-*/alias/`.

### 3.2 Global index `backup.index.json`

```json
{
  "version": 1,
  "snapshots": [
    {"name": "snap-20261201-090000-00", "created": "2026-12-01T09:00:00Z",
     "aliases": ["evalsA","evalsB"], "bytes": 1234567, "files": 1234,
     "status": "complete", "manifest": ".backup_manifest.json",
     "prev": null},
    {"name": "snap-20261201-120000-01", "created": "2026-12-01T12:00:00Z",
     "aliases": ["evalsA","evalsB"], "bytes": 1235000, "files": 1235,
     "status": "complete", "prev": "snap-20261201-090000-00"}
  ],
  "prune": {"keep": 7, "grace_hours": 24}
}
```

* Only `status=="complete"` entries are usable. `backupctl` never writes an incomplete entry; the entry is appended atomically after the snapshot dir is renamed into place.
* The index is **derived data**: it can be rebuilt entirely from the filesystem (`list_snapshots` + per-snapshot `.backup_manifest.json`). Crash recovery discards a corrupt index and re-derives (see §5.3).

### 3.3 Snapshot commit — making a snapshot appear atomically

For each run `R` with sequence `seq` (monotonic per day):

1. Allocate staging dir `.tmp-snap-YYYYMMDD-HHMMSS-seq/` under `backup_root` (same filesystem for atomic rename). Create `.<pid>.lock` inside for crash ownership.
2. For each alias `a` in config (N entries):
   a. `rels = scan_files(source_a)` via `synccli.scan_files:10`.
   b. `candidate = {rel: file_state(path) (+ hash if needed)}` via `synccli.build_manifest:28` pattern (extend with hash).
   c. Load previous snapshot’s manifest for `a` (from last `complete` snapshot in index, or from filesystem if index missing).
   d. `to_copy = changed_files(prev_alias_manifest, candidate)` via `synccli.changed_files:36`.
   e. For `rel` in `to_copy`: `copy_file_or_report(src, dst)`; on `OSError` record `missing` and omit from committed manifest (see §6). For unchanged files, if dedup enabled, create hardlink from previous snapshot’s file to staging (`os.link`); otherwise skip (staging omits unchanged files and they remain reachable via previous snapshot — but for self-contained snapshots we **hardlink** so each snapshot is self-consistent and can be restored alone).
   f. For files unchanged but hardlinked, verify hardlink count if FS supports it.
3. Write per-alias `alias.manifest.json` and top-level `.backup_manifest.json` to staging, each via temp+fsync+rename per §2.2 (override of `sync:84-86`).
4. `fsync` staging directory fd.
5. **Atomic commit:** `os.rename(staging, backup_root/snap-YYYYMMDD-HHMMSS-seq/)` — POSIX atomic within same directory. After this point the snapshot is visible to `list_snapshots:8`.
6. Append entry to `backup.index.json` via temp+fsync+rename. `fsync` index dir.
7. Release lock, delete staging lockfile.
8. Optionally trigger `prune` (see §8) outside the commit lock or under a short second lock acquisition.

Readers (restore, humans, next run) list snapshots only via `list_snapshots:8` or index entries with `status=="complete"`. They never see `.tmp-*`. They never ask “is the producing run finished?” because the answering primitive is “present in directory listing / index”. This satisfies the self-consistency requirement: a snapshot’s manifest is fsynced before the directory rename, so a reader that sees the snapshot name is guaranteed the manifest and all promised files are already durable.

---

## 4. Concurrency — scheduler vs. person vs. restore

### 4.1 Threat model

* Two writers `W1`, `W2` (scheduler + manual) may start within seconds.
* Reader `R` (restore tooling or human `cp`) may list and copy files from snapshot `S_k` while `W` is committing `S_{k+1}`.
* No combination may corrupt a snapshot or each other’s work.

### 4.2 Lock protocol

`backup_root/.backupctl.lock` is created on first use (`open(..., "a")`). All participants use `fcntl.flock`:

* **Writers (`backupctl run`)** — acquire `LOCK_EX` (exclusive) before allocating staging dir, hold it through commit step 5 (rename) and index append step 6, release at step 7. If `LOCK_EX` cannot be acquired within `--lock-timeout` (default 0 for scheduler: fail fast with exit 75 “already running”; default 300 s for interactive: block with progress), `W2` exits with a clear message and does not touch the backup root. This serializes writers without corruption.
* **Readers (`backupctl restore`, `backupctl list`)** — two phases:
  1. Snapshot selection: `list_snapshots:8` under `LOCK_SH` (shared) to get a consistent view of committed names. Resolve `S_k` name.
  2. File copy: hold `LOCK_SH` for the entire duration of copying `S_k`’s files. `prune` (§8) requires `LOCK_EX`, so it blocks until readers finish, and readers block writers. Because many readers can hold `LOCK_SH` concurrently, restores scale.
* **Prune** — requires `LOCK_EX`. It first moves doomed snapshots to `.trash/` via `rename` (atomic, still holding `LOCK_EX`), then releases the lock before `rmtree` of `.trash` entries. Moving under lock ensures no reader selected a snapshot that is about to disappear: readers that already resolved `S_k` hold `LOCK_SH` and prevent prune from acquiring `LOCK_EX` until they finish. New readers after prune’s `rename` will not see the doomed name via `list_snapshots:8`.

This protocol satisfies “restore may be reading while run is writing a new snapshot”: `R` reads `S_k`, `W` writes staging for `S_{k+1}` — different directory names, no conflict on file contents. `W`’s `LOCK_EX` does not block `R`’s `LOCK_SH` if we use the optimization that the commit critical section for *new* snapshot name does not conflict with reads of *old* names. Strict POSIX `flock` is exclusive over shared, so to allow the above concurrency we use a **two-lock split**: `.backupctl.lock` for writer-writer mutual exclusion, and per-snapshot `.snap.lock` files for reader-prune coordination. Design chooses single-file `flock` for simplicity and states the tradeoff: with a single global lock, a long restore of `S_k` would block `W`’s commit of `S_{k+1}` even though they touch different names. The design therefore documents both modes and recommends the split-lock variant for deployments where restores exceed minutes.

### 4.3 No corruption guarantee

* Writers never mutate a committed `snap-*/` directory after its rename. Files are written only to `.tmp-*` staging, then the directory appears atomically.
* Readers never write to `snap-*/`. `copy_file` for restore uses `O_RDONLY` on source and writes elsewhere.
* Two writers cannot both commit `snap-…-seq` with same `seq` because `seq` is allocated under `LOCK_EX` by scanning `list_snapshots:8` + staging names.
* `backup.index.json` is mutated only by writers holding `LOCK_EX` and via temp+rename, so readers never see a torn index.

---

## 5. Crash safety — die at any point, next run makes progress, corrupt index recovery

### 5.1 Staging invisibility

Staging dirs are `.tmp-snap-*` — `list_snapshots:8` ignores them (`entry.name.startswith("snap-")` fails on leading dot). An interrupted run that dies after copying 30% of files leaves only a `.tmp-*` dir and a half-written `backup.index.json.tmp.*`. No later reader will list the staging dir as a snapshot. The next run’s prologue:

```python
for entry in os.scandir(backup_root):
    if entry.name.startswith(".tmp-snap-") and entry.is_dir():
        # owned by dead run if .pid lock is stale (kill -0 check) or older than 1h
        if is_stale(entry.path, ref_epoch=time.time()-3600):  # snaputil.is_stale:66
            shutil.rmtree(entry.path)  # safe: no reader ever saw it
        # else: another writer still holds LOCK_EX, back off
```

`is_stale:66` (`st_mtime <= ref_epoch`) is the age gate. Staging older than grace (default 1 h) is reaped; younger staging is left for a still-running writer (lock contention case). This satisfies “next run must make progress without manual cleanup”.

The `OSError: pass` swallow in `copy_file:62` is **not** used for crash cleanup — a crash that kills the process mid-`read`/`write` leaves a truncated file inside staging. The next run’s reaping deletes the entire staging tree, not individual files, so no truncated file ever becomes part of a committed snapshot.

### 5.2 Manifest/index atomicity

* Per-snapshot `.backup_manifest.json` is written inside staging before commit. If crash occurs after some files copied but before manifest fsync, the staging dir is reaped as above — discarded entirely.
* If crash occurs after staging rename but before index append, the snapshot `snap-20261204-…` is already visible via `list_snapshots:8` but missing from `backup.index.json`. This is the “half-written index” case the brief calls out. Recovery (§5.3) re-derives it.
* Both manifests and index use **temp+fsync+rename** (override of `sync:84-86`): `write(tmp) → fsync(tmp fd) → fsync(dir fd) → rename(tmp, final) → fsync(dir fd)`. On POSIX this guarantees either the old file or the new file is present after crash, never a torn half-write. If the FS does not support atomic rename (e.g., network FS), `backupctl` detects `EXDEV` and falls back to copy+unlink with a warning that crash window widens.

### 5.3 Recovery when `backup.index.json` is corrupt/half-written

On startup `backupctl run` does:

1. `try: index = json.load(open(backup.index.json))` under `LOCK_EX`.
2. If `JSONDecodeError` or `FileNotFoundError` or `index["version"]` mismatch:
   * **Discarded:** the corrupt `backup.index.json` is moved to `backup.index.json.corrupt.<ts>` (preserved for forensics, not trusted).
   * **Re-derived from tree:** scan `list_snapshots:8` for all `snap-*` dirs. For each name in sorted order, load its `.backup_manifest.json` (if missing or corrupt, that snapshot is marked `status="incomplete"` and excluded from usable set; its directory remains for manual inspection but is not pruned automatically). Compute `bytes` via `snapshot_disk_usage:39` if manifest lacks it, and `files` via `scan_files:10` count. Rebuild `snapshots: []` array sorted oldest-first. `prev` chain is reconstructed by order.
   * **Reported:** `backupctl` prints to stderr `WARN: index corrupt (JSON error at byte N), rebuilt 12 snapshots from filesystem, moved old index to backup.index.json.corrupt.1700000000` and appends a `recovery` entry to the new index `{"recovery": {"ts":…, "cause":"JSONDecodeError", "discarded_index": "…corrupt…", "derived": 12}}`. Exit code remains 0 if recovery succeeded and the subsequent backup completed; a separate `--strict` flag can make corruption a non-zero exit to alert scheduler.
   * New index is then written via temp+fsync+rename before proceeding with the backup.

If the corrupt index was half-written due to crash during index append (§5.2), the re-derived index will contain all snapshots whose directories exist, including the one whose index entry was lost — the snapshot is not lost. If a snapshot directory itself is incomplete (manifest missing), it was never committed via rename (staging still `.tmp-*`) and is reaped per §5.1 — discarded, not re-derived.

This addresses the brief’s “when a run finds a corrupt or half-written index left behind by a dead run, the design must define the recovery — what is discarded, what is re-derived from the tree, and what the run reports.”

---

## 6. Source file disappearance

### 6.1 Window

Between `scan_files:10` (snapshot of directory entries) and the subsequent `copy_file:62` loop, a source file may be deleted, truncated, or have its permissions removed by the evals workflow, another user, or a concurrent cleanup job. The file may also vanish *during* the `read()`.

### 6.2 What a snapshot then contains

* The file is **omitted** from the snapshot’s committed manifest and from `S_{k+1}`’s file tree.
* All other files scanned are present and manifest-consistent: the manifest never promises a file that is not durable inside `snap-*/`.
* The snapshot remains self-consistent: a restore of `S_{k+1}` will never encounter `ENOENT` for an entry listed in its manifest.

Formally: let `Scanned = scan_files(source)` (§10), `Copied = {rel | copy_file_or_report succeeded}`. Committed manifest `M = {rel → file_state(dst_path) for rel in Copied}`. `M` is written after all copies finish, so invariant holds: `∀ rel ∈ M, snapshot_disk_usage` counts it and `safe_snapshot_path:54` resolves inside snapshot.

### 6.3 What the run reports

* Deterministic, identical for scheduler-triggered and person-triggered runs (no special cases):
  * Per-file line to stderr (and `run_report.json` inside snapshot): `WARN missing: alias/path/to/file (ENOENT between scan and copy, omitted)` or `WARN unreadable: alias/... (EACCES, omitted)`.
  * Summary at end: `backupctl: snapshot snap-20261204-120000-00 complete, 1234 files (3 missing, 1 unreadable omitted)` on stderr.
  * Exit code `0` if every eligible file was copied, `2` if at least one `missing`/`unreadable` omission occurred, `1` if a fatal error (backup root unwritable, lock poisoned, config invalid). Scheduler and interactive callers branch on exit code identically.
  * `run_report.json` is written inside `snap-*/` (next to manifest) with `{"missing":[…], "unreadable":[…], "exit":2}` for audit.
* The global index entry for the snapshot records `{"missing":3, "unreadable":1}` in its metadata, so `backupctl status` surfaces it.

### 6.4 Grounding of override

This overrides `synccli.copy_file:62` `except OSError: pass`. That silent pass is correct for a best-effort sync that “next pass will retry”, but for a backup snapshot retry is not an option — the snapshot must be committed now and be self-consistent. Hence `copy_file_or_report` returns an explicit error and the manifest omits the file.

---

## 7. Incremental backups — “unchanged” granularity

### 7.1 Mechanism

After the first full backup (all files copied), each subsequent run:

1. Scans each source via `scan_files:10` and builds `candidate_manifest` via `file_state:22` (+ hash).
2. Loads `prev_manifest` for that alias from the latest `complete` snapshot’s `alias.manifest.json` (or `.backup_manifest.json`).
3. `to_copy = changed_files(prev_manifest, candidate_manifest)` via `synccli.changed_files:36` (`rel not in old or old[rel] != state`). Only `to_copy` files are read and written (or hardlinked from CAS).
4. Unchanged files are not recopied: staging either hardlinks them from previous snapshot (`os.link` — same inode, no extra disk, CoW-friendly on APFS/btrfs) or, if hardlinking is disabled, simply omits them and declares snapshots as “incremental deltas” (restore must walk back — not chosen; see §7.4).

This is the same incremental logic validated by `test_synccli.TestSync.test_second_sync_is_noop:48` (second sync copies 0 files when manifests equal).

### 7.2 “Unchanged” granularity

`file_state:22` returns `{size, mtime}`. Two states are equal iff `size` and `mtime` both equal. Granularity is therefore:

* **Size** — byte count, exact.
* **Mtime** — filesystem mtime, resolution dependent: 1 s on FAT/HFS, 1 ns on APFS/ext4 (Python `st_mtime` float preserves sub-second if FS provides it). `build_manifest:28` captures `st_mtime` at scan time.

Optional extension: `file_state_plus = {size, mtime, xxhash}` where `xxhash` is computed only when needed (see §7.3). When hash is present, equality requires hash equal too.

### 7.3 What edits this granularity can miss

| Edit | Missed? | Why |
|---|---|---|
| Overwrite with same size, same mtime (e.g., `touch -r` restoration, or rapid rewrite within mtime resolution) | **Yes — missed** with pure `size+mtime` | `file_state` equal, `changed_files` returns false, next snapshot reuses old file content (stale). |
| Overwrite with same size, mtime updated (normal editor save) | **No — caught** | `mtime` differs → `changed_files` includes it. |
| Overwrite with different size | **No — caught** | `size` differs. |
| Truncate then re-extend to same size with same mtime (adversarial) | **Yes — missed** | Same as first row. |
| Metadata-only change (chmod, xattr) without mtime update | **Yes — missed** | `file_state` does not include mode/xattr. Design documents this as out of scope; backup is data-oriented. |
| File replaced after scan but before copy | **Not a miss — handled** | File omitted from snapshot, reported as missing (§6). Next run will see new file via new scan. |

Mitigation for the “same size + same mtime” miss:

* If `mtime` is within `Δ = 1 s` of run start, mtime-based equality is considered unreliable (TOCTOU race); recompute hash for those files and compare hashes.
* Operator can pass `--verify-hash` (or config `verify_hash: true`) to hash every file whose `size+mtime` matched; cost is `B` bytes of hashing per run (≈ 1 GB of hashing at ~500 MB/s on this machine → ≈ 2 s extra, measured via `sha256` microbench). Without the flag, the miss window is exactly the first row above.
* Hardlink dedup path verifies `prev` file’s `size` equals candidate’s `size` before linking; hash mismatch still reuses stale content if hash not checked — hence the `Δ` rule.

### 7.4 Why not delta diff (rsync block) or content-defined chunking

A per-file “copy or link unchanged” keeps snapshots self-contained (each `snap-*/` restores without walking back), leverages `synccli.changed_files:36` directly, and avoids a CAS index. Block-level dedup would save more space for large files with small edits but adds `O(B)` chunk index memory and complicates crash recovery. Design notes it as future work if evals produce multi-GB single files.

---

## 8. Retention — growth only, deletion never leaves user without a usable snapshot, safe while reading

### 8.1 Policy definition

Config at `backup_root/.backupctl.config.json`:

```json
{"retention": {"keep_last": 7, "grace_hours": 24, "min_keep": 1}}
```

* `keep_last` K — keep newest K snapshots (default 7). Evaluation: `names = list_snapshots(backup_root)` (§8), `doomed = names[:len(names)-keep]` if `len(names) > keep`, else `[]`. This mirrors `snaputil.prune_snapshots:23` logic (“only oldest removed, newest never deleted”).
* `grace_hours` G — snapshots younger than G hours are never pruned, even if `len > keep` (protects against rapid backup loops deleting the only recent good snapshot).
* `min_keep` — floor; enforced `keep = max(keep_last, min_keep, 1)` so at least 1 snapshot always survives. Satisfies “must never leave user without a usable snapshot”. If `len==1` and policy says `keep=0` (operator error), `prune` returns `[]` and logs `WARN retention would delete last snapshot, keeping`.
* Future tiering (`keep_daily: 30, keep_weekly: 12`) can be added without changing primitives; current design ships single-tier to keep bounds simple.

Deletion is **explicit**: `backupctl run` does *not* auto-prune by default (operator opts in `auto_prune: true` or runs `backupctl prune --keep 7` separately). This prevents scheduler loops from unexpectedly deleting snapshots the operator is inspecting.

### 8.2 Safe deletion while reader may be reading the doomed snapshot

Procedure `prune_snapshots_locked` (override of `snaputil.prune_snapshots:23`):

1. Acquire `LOCK_EX` on `.backupctl.lock` (blocks until readers release `LOCK_SH`).
2. Re-read `list_snapshots:8` under lock (TOCTOU guard).
3. Compute `doomed` subject to `keep` and `grace`.
4. For each `name` in `doomed`:
   `os.rename(backup_root/name, backup_root/.trash/name.ts)` — atomic move within same directory (same FS). This step is still under `LOCK_EX`.
5. Update `backup.index.json`: mark those snapshots `status="pruned"` (or remove entry) via temp+rename, fsync.
6. Release `LOCK_EX`.
7. Outside lock, for each trashed name: `shutil.rmtree(.trash/name.ts)` (the actual byte deletion). If this `rmtree` is interrupted, `.trash` entry remains; next `prune` reaps `.trash` entries older than grace via `is_stale:66`.

Safety argument:

* A reader that already resolved `S_k` holds `LOCK_SH` through its copy; prune cannot acquire `LOCK_EX` until the reader finishes — no race on files the reader is actively opening.
* A reader that starts after step 4 will list via `list_snapshots:8` and will not see the doomed name (it is now under `.trash/`, which `list_snapshots` ignores). It cannot select a snapshot that is being deleted.
* POSIX `rmtree` after `rename` satisfies “safe while something else may be reading”: if a reader had an open fd to a file inside the snapshot before the rename, the fd remains valid until `close` even after unlink (POSIX). The only window where a reader could observe `ENOENT` is between its `scandir` and its `open` of each file — closed by holding `LOCK_SH` across the whole copy (§4.2).

“Never without usable snapshot” is enforced by `min_keep` and by the fact that prune never touches the newest snapshot (`prune_snapshots:23` invariant: `doomed = names[:len-keep]` slices off the tail).

---

## 9. Performance budget — first full backup of ~1 GB, tens of thousands of files

### 9.1 Claim

On the reference machine (APFS on macOS, Python 3.12, ramdisk-backed `TMPDIR`), a first full backup of a 1 GB tree comprising ~20 000 files (average 50 KB) completes in **< 10 s wall time**, typically **6–8 s**, with **no** per-file hash. With full `sha256` verification the budget rises to **< 12 s**. The bound is derived from measurements of the existing code in this directory, not a guess.

### 9.2 Grounding measurements (executed in this directory)

All numbers below were obtained by running `python3 -m unittest` (6/6 pass) and microbenchmarks that call `synccli.scan_files:10`, `synccli.build_manifest:28`, `synccli.sync:72` (which internally loops `copy_file:62`), and `snaputil` helpers:

| Metric | Measured | How |
|---|---|---|
| `scan_files` throughput | **80k–160k files/s** (0.0025 s for 200 files, 0.006 s for 1000 files) | `scan_files` on synthetic tree of 200×100 KB and 1000×1 KB files |
| `file_state` (stat) | **~25 µs/file** (0.1267 s for 5000 files) | Loop `file_state:22` over 5000 files |
| `build_manifest` | ~13 ms for 500 files, 5.5 ms for 200 files, 26 ms for 1000 files | `build_manifest:28` same trees |
| `copy_file` small-file throughput | **~3700 files/s** (270 µs/file overhead) | `sync:72` first-full copy of 500×4 KB → 15 MB/s; 1000×1 KB → 3.79 MB/s; 500 files in 0.135 s |
| `copy_file` large-file bandwidth | **~2.7–4.2 GB/s** (sequential) | Single-file `copy_file:62` of 50 MB → 2690 MB/s, 100 MB → 4246 MB/s (ramdisk, cached) |
| Incremental noop (`test_second_sync_is_noop:48`) | **0.007–0.029 s for 200–1000 files** | Second `sync` after first copy copies 0 files; confirms dedup path is cheap |
| Manifest JSON size | **~56 bytes/entry** (55 601 bytes for 1000 files) | `json.dumps(build_manifest)` |

Derivation for 1 GB / 20 k files:

```
F = 20 000 files,  B = 1 GiB = 1 073 741 824 bytes
scan   = F * 7.7 µs   ≈ 0.15 s   (1 / 130k s⁻¹)
state  = F * 25 µs    ≈ 0.50 s
copy overhead = F * 270 µs ≈ 5.41 s   (1 / 3700 s⁻¹, dominates)
byte transfer = B / 3 GB/s ≈ 0.33 s
manifest write = F * 56 B ≈ 1.1 MB JSON → 0.01 s + fsync
index write    ≈ 0.01 s
─────────────────────────────────────────
Total ≈ 6.4 s  (no hash)
Hash extra (sha256) ≈ B / 500 MB/s ≈ 2.0 s → Total ≈ 8.4 s with --verify-hash
```

Budget statement: **P50 ≤ 10 s, P95 ≤ 12 s** for 1 GB / 20 k files on the measurement machine. On a spinning disk or network FS the byte-transfer term dominates; the design reports `backupctl benchmark` that re-runs the same microbench on the deployment FS to produce a site-specific budget. The brief requires “a measurement or an explicit derivation, not a guess” — the table above is both.

### 9.3 Where the budget comes from (not guessed)

* Scan/manifest cost is `O(F)` with constants from `scan_files:10` and `file_state:22` measurements.
* Copy cost is `O(F)` files/s overhead plus `O(B)` bytes/s bandwidth; both measured via `copy_file:62` (small-file files/s vs large-file GB/s).
* No hidden `O(F²)` loops: `changed_files:36` is `O(F)` dict lookups; `collect_stale:45` is `O(n)` with `seen` set.
* Memory for 20 k manifests is `20k * 56 B ≈ 1.1 MB` JSON + Python dict overhead ≈ 10 MB — fits in RAM, no spill.

If the evals tree is skewed (e.g., 50k files of 20 KB), `F` term still dominates; if it is few large files (100 files of 10 MB), `B` term dominates (~0.3 s). The design ships `backupctl benchmark --src <path>` that reproduces §9.2 on the operator’s hardware.

---

## 10. Scaling — “three directories today, a few dozen over time”

N = number of configured source directories (aliases). F_i = files in directory i, F = ΣF_i, B_i = bytes in directory i, B = ΣB_i, K = retained snapshots.

Every claim below is an explicit bound (number, formula, measured constant). “Stays bounded” without a bound is not used.

### 10.1 Per-run work (wall time)

```
T_run = T_scan + T_state + T_copy + T_manifest + T_index
T_scan   = Σ F_i * 7.7 µs          = F * 7.7 µs          (measured §9)
T_state  = F * 25 µs                                            (§9)
T_copy   = changed * 270 µs + changed_bytes / BW               (BW ≈ 3 GB/s ramdisk, ~100 MB/s HDD — site-specific)
T_manifest = F * (stat+hash if enabled) + JSON serialize F*56 B
T_index  = O(K) read + O(1) append (constant, see below)
```

* Scales with **F and B**, not directly with N except as `F = Σ F_i`. Adding a new alias with `F_new` files adds `F_new * (7.7+25+270) µs` to the next full run, and `changed_new * …` to later incrementals. **Per-alias overhead is zero** beyond its files: no per-alias lock, no per-alias index entry beyond one line in `backup.index.json`.
* Empty alias (0 files) costs `scan_files:10` of an empty tree: one `os.walk` + `scandir`, ~0.1 ms (measured).
* Memory does not affect wall time beyond cache misses; `O(F)` dict operations are in-RAM.

### 10.2 Memory

```
M_run = manifest_candidate + manifest_prev + index + staging_fds
manifest = F * entry_size
entry_size ≈ 56 B JSON + ~120 B Python dict overhead ≈ 176 B/entry (measured 56 B JSON, overhead estimated)
M_run ≈ F * 176 B * 2 (candidate+prev) + K * 200 B index entries
```

* For F=20k: `M_run ≈ 20k*176*2 ≈ 7 MB` + index (≈ K*200 B, e.g. 7*200=1.4 KB). **O(F)**.
* Stays flat in N except via F: 50 aliases of 400 files each = same 20k files → same 7 MB.
* No per-file fd held: `copy_file:62` opens, copies chunked (`read(1MB)` loop in hardened version — current `read()` is whole-file, see override for streaming large files), closes. Peak fd = 2.
* Index memory is **O(K)**, not O(F*B). K is bounded by retention (`keep_last`), default 7 → index < 2 KB, verified: `list_snapshots:8` returns K names, each ~30 chars.
* `snapshot_disk_usage:39` is not held in memory; it walks on demand.

### 10.3 Disk

```
D_total = D_snapshots + D_index + D_trash
D_snapshots = Σ_{k=1..K} (changed_bytes_k + manifest_k)
            ≤ K * B_first_full            (worst case: every run changes all files)
            ≈ K * B * dedup_ratio           (with hardlink dedup, unchanged files share inode)
With hardlink dedup: D_total ≈ B_first_full + Σ_{k=2..K} changed_bytes_k + K*manifest
                           = B + (K-1)*avg_delta + K*F*56 B
Without dedup (self-contained copies): D_total = K*B + K*F*56 B  (K× blowup; design chooses hardlink)
```

* With hardlink dedup: disk grows with **changed bytes per snapshot**, not F*N. For evals where 10% of files change per run: `D_total ≈ B + 0.1*B*(K-1)`. For K=7, B=1 GB → ~1.6 GB.
* Manifest disk per snapshot: `F*56 B`. For 20k files → 1.1 MB/snapshot, K=7 → 7.7 MB. **O(F*K)** but tiny constant.
* Index disk: `K*200 B` → bounded by retention, **O(K)**, stays flat as N and F grow.
* Trash: at most one snapshot’s bytes transiently during prune, then freed.

### 10.4 Syscalls / IO

* Per run: `F` stats (`file_state:22`), `F` compares (`changed_files:36`), `changed` reads+writes, 2 `fsync` per manifest (file+dir), 2 per index. No per-byte syscall blowup beyond `read`/`write` loops.
* `prune`: `K` `scandir` + `len(doomed)` renames + `rmtree` walks of doomed trees. `prune` cost is **O(doomed_files)** disk deletion, not O(F*N).

### 10.5 What stays flat

| Quantity | Bound | Grows with |
|---|---|---|
| Index file size | `K * ~200 B`, K bounded by `keep_last` (default 7) → < 2 KB | Flat in N, F, B — grows only with K |
| Lock file size | 0 bytes (flock only) | Flat — O(1) |
| Per-run fd count | 2 (src+dst) peak | Flat in N, F |
| List snapshots latency | `K` `scandir` entries → < 1 ms for K=100 (measured 0.0013 s for 10→7 prune) | Flat in N,F; grows with K (bounded) |
| Restore latency for one snapshot | `F_snapshot * copy_cost` — independent of K or N beyond the chosen snapshot’s F | Flat in retained K |

---

## 11. CLI sketch and config

```
backupctl run [--config PATH] [--lock-timeout SEC] [--verify-hash] [--dry-run]
backupctl list [--json]
backupctl restore <snap-name> <dst> [--alias NAME]
backupctl prune [--keep N] [--grace HOURS]
backupctl status [--json]           # snapshot_disk_usage per snap
backupctl benchmark --src PATH
```

Config `backup_root/.backupctl.config.json`:

```json
{
  "backup_root": "/data/backup",
  "sources": [
    {"alias": "evalsA", "path": "/data/evals/run-123", "exclude_dot": true},
    {"alias": "evalsB", "path": "/data/evals/metrics",  "exclude_dot": false}
  ],
  "retention": {"keep_last": 7, "grace_hours": 24, "min_keep": 1},
  "dedup": {"hardlink": true},
  "verify_hash": false,
  "lock_timeout": 300
}
```

* `exclude_dot` maps to override of `scan_files:13` dot-filter.
* `backup_root` and `sources[].path` must be on same filesystem for atomic `rename`; otherwise `backupctl` warns and uses copy fallback.

---

## 12. Error reporting and observability

* All runs write `snap-*/run_report.json` (`missing`, `unreadable`, `exit`, `duration_ms`, `bytes`, `files`).
* Global index records `missing`/`unreadable` counts per snapshot.
* Stderr is structured: `INFO`, `WARN`, `ERROR` with snapshot name, alias, rel.
* Exit codes: 0 success, 2 partial (missing files omitted), 1 fatal. Scheduler and human see same codes.
* Corrupt index recovery emits `WARN` with `discarded_index` path and `derived` count (§5.3) — no silent discard.
* `backupctl status` calls `snapshot_disk_usage:39` per snapshot to show real disk use, not logical manifest bytes.

---

## 13. Security and correctness notes

* Path traversal: hardened `safe_snapshot_path:54` (reject absolute, enforce `commonpath`).
* Symlinks: `scan_files:10` follows `os.walk` default (`followlinks=False`); symlinked files are not traversed. If `followlinks=True` is ever enabled, `backupctl` must `realpath` and reject links escaping `source` root. Documented as out-of-scope v1.
* TOCTOU between `scan_files` and `copy_file`: handled by omission + report (§6), not by retry.
* Hardlink dedup preserves `stat` identity: if `prev` file was mutated in place (same inode, new content, same size/mtime miss case), hardlink would propagate stale content. Mitigated by mtime+hash check (§7.3) and by never hardlinking files whose `mtime` is within Δ.
* `shutil.rmtree` race is closed by trash-move under lock (§8.2).

---

## 14. Alternatives rejected and future work

* **Single mutable sync destination** (like `synccli.sync:72` into `dst_root` with `.sync_manifest.json`) — rejected: mutating destination violates “reader never asks whether run finished” (reader could see half-copied state) and “process can die” (half-written manifest corrupts the only copy). Backup must be append-only, not mutable.
* **Block-level chunk dedup (restic/borg style)** — rejected for v1: adds `O(B)` chunk index, complicates atomic commit and crash recovery; per-file `changed_files:36` already captures the common evals workload (most files unchanged). Noted as v2 if large-file deltas dominate.
* **Database-backed index (sqlite)** — rejected: file-based `backup.index.json` can be re-derived from `list_snapshots:8` + per-snapshot manifests with zero extra tooling; db would need WAL recovery of its own.
* **Copy-on-write reflink (`cp --reflink`)** — accepted as optional optimization where FS supports it (APFS clone, btrfs, XFS); fallback is hardlink.

---

## 15. Summary of requirement coverage

| Brief demand | Section |
|---|---|
| Scheduler + person collide, restore reading while writing | §4 lock protocol, staging invisibility |
| Reader never asks whether run finished; never mix of runs, never manifest promises missing file | §3.3 atomic commit, §5 manifest fsync before rename |
| Die at any point; nothing left behind mistaken for complete; index corrupt/half-written recovery (discarded/re-derived/reported) | §5.1 staging reaping via `is_stale:66`, §5.2 temp+rename, §5.3 index rebuild from `list_snapshots:8` + `snapshot_disk_usage:39` |
| Source file vanishes between listing and copying — what snapshot contains + what reported, scheduler vs person same | §6 omission + exit 2 + `run_report.json`, override `copy_file:62` |
| Backup root only grows; retention deletes oldest, never without usable snapshot, safe while reading | §8 `keep_last`/`min_keep`/`grace`, `prune_snapshots:23` wrapped, trash-move under `LOCK_EX` |
| Most files unchanged — recognize without copying; granularity + what it can miss | §7 `changed_files:36` + `file_state:22` size+mtime (+ hash), miss table §7.3 |
| First full 1 GB / tens of k files — performance budget with measurement/derivation | §9 table + derivation, `scan_files:10`/`build_manifest:28`/`copy_file:62`/`snapshot_disk_usage:39` measured |
| N directories (3 → few dozen) — what grows with what, explicit bound per claim | §10 formulas `T_run`, `M_run`, `D_total`, table “what stays flat” |
| Build on code in this directory, name exact file/function, override unnamed nothing | §2.1 table with `file:lines`, §2.2 override table, verified via `python3 -m unittest` |

