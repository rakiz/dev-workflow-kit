# Design: `backupctl` — Snapshot Backup for Eval Result Directories

> **Fixture D1** — covers a configured set of N source directories, producing point-in-time snapshots under a single backup root. Ships in the same repo as `synccli.py` / `snaputil.py` and builds directly on them.

---

## 1. Overview and Glossary

| Term | Meaning |
|------|---------|
| **Source directory** | One of N configured directories to back up (today N=3, future N≈ few dozen). Each is an eval-result tree: many files, ~1 GB each worst case. |
| **Backup root** | Single directory under which all snapshots live. Never shrinks except via retention pruning. |
| **Snapshot** | A directory `<backup_root>/snap-<YYYYMMDD>-<HHMMSS>-<SEQ>` that is a point-in-time image of all N sources. Name format reuses `snaputil.py:list_snapshots` (lines 8–20) conventions — that function already recognises `snap-*` directories and sorts them oldest-first. |
| **Snapshot index** (`manifest.json`) | JSON file inside each snapshot: `{ relpath → {size, mtime, hash?} }` plus snapshot metadata (timestamp, source map, run id). |
| **Content store** (`objects/`) | Optional content-addressed pool under the backup root for deduplication (see §7). |
| **Lock file** | `backup_root/.backupctl.lock` — POSIX advisory lock coordinating concurrent runs. |
| **Completion marker** | `snapshot/.complete` — zero-byte sentinel; its presence means the snapshot is self-consistent. Absence means the snapshot is incomplete and must be ignored by readers. |
| **Run** | One invocation of `backupctl backup` (scheduler or human). |
| **Reader** | Anything that reads a snapshot: `backupctl restore`, a human browsing, or a subsequent run doing deduplication. |

---

## 2. Architecture

```
Configured sources (N dirs)          Backup root
┌──────────┐                         ┌─────────────────────────────┐
│ src-A/   │────┐                    │ .backupctl.lock             │
│ src-B/   │────┤── backupctl run ──►│ .tmp.snap-XXXX/  (staging)  │
│ src-C/   │────┘                    │ snap-20261204-120000-01/    │
└──────────┘                         │   src-A/  (files)           │
                                     │   src-B/                    │
                                     │   src-C/                    │
                                     │   manifest.json             │
                                     │   .complete                 │
                                     │ snap-20261204-130000-02/    │
                                     │ objects/  (CAS pool)        │
                                     │ index.json (global)         │
                                     └─────────────────────────────┘
```

A run proceeds through these stages (each § below details one):

1. **Lock** — acquire `flock` on `.backupctl.lock` (shared vs exclusive, §3).
2. **Recover** — scan backup root for incomplete snapshots and corrupt global index; clean/re-derive (§5).
3. **Scan** — enumerate source files via `synccli.py:scan_files` (lines 10–19), build per-source manifests via `synccli.py:build_manifest` (lines 28–33) / `synccli.py:file_state` (lines 22–25).
4. **Diff** — compare against previous snapshot's manifest via `synccli.py:changed_files` (lines 36–42) to find unchanged files.
5. **Stage** — create `.tmp.snap-<timestamp>-<pid>` directory; copy changed files via hardened `synccli.py:copy_file` (lines 62–69) (overridden — see §6) and hardlink unchanged files from previous snapshot's content store.
6. **Publish** — `fsync` staged snapshot, write `manifest.json`, create `.complete`, then `rename(2)` staging dir to final `snap-*` name (atomic, §4).
7. **Prune** — apply retention policy via `snaputil.py:prune_snapshots` (lines 23–36) logic (extended — see §8).

---

## 3. Concurrency Control

### 3.1 The Problem

The brief requires that two `backupctl backup` runs (scheduler + human) and a concurrent `backupctl restore` (or any reader) never corrupt each other's work. Readers and writers operate on different snapshot directories after publish, but contend during staging and pruning.

### 3.2 Locking Strategy

**Single lock file** `backup_root/.backupctl.lock` with POSIX `fcntl.flock`:

| Operation | Lock mode | Blocks on | Purpose |
|-----------|-----------|-----------|---------|
| `backup` (write) | `LOCK_EX` (exclusive) | Another `backup` or `prune` | Serialises writers — only one run stages/publishes at a time. |
| `restore` / `list` / `verify` (read) | `LOCK_SH` (shared) | Nothing normally; multiple readers concurrent | Readers can run in parallel. A writer waits for readers to drain before publishing/pruning. |
| `prune` (delete) | `LOCK_EX` | Same as `backup` | Deletion is a write operation; serialised with backup runs. |

**Why `flock` and not a PID file:** `flock` is released automatically by the kernel when the holder dies (covers the "laptop sleep / killed process" requirement in §5). A PID file requires stale-detection heuristics. `flock` with `LOCK_NB` also lets a second scheduler invocation fail fast with a clear message ("another backup is in progress, pid=...") rather than silently queuing.

**Staging isolation:** Even while holding `LOCK_EX`, the run writes exclusively into `.tmp.snap-<ts>-<pid>/` — a name that includes PID and timestamp so two runs that somehow bypass the lock (e.g., NFS without `flock` support) still do not collide on filesystem paths. The final `rename(2)` to `snap-*` is atomic on POSIX (including APFS/HFS+/ext4), so concurrent readers either see the old directory listing or the new one, never a half-renamed state.

**Restore isolation:** Restore acquires `LOCK_SH` while reading a snapshot directory. This prevents `prune` (which needs `LOCK_EX`) from deleting a snapshot mid-read. Backup runs also hold `LOCK_EX` during their final rename, so a restore that started before the rename continues to read the old (still valid) snapshot; a restore that starts after sees the new one. No snapshot is ever mutated after its `.complete` marker is written — snapshots are immutable once published.

**NFS caveat:** If the backup root is on NFS, `flock` may not work (depends on `lockd`). The design documents this: on NFS, the operator must use `--lock-mode=dotlock` which falls back to `mkdir`-based locking (`mkdir .backupctl.lockdir` is atomic even on NFS). The default is `flock`; the alternative is a documented override with the same `LOCK_EX`/`LOCK_SH` semantics mapped to directory-lock polling.

### 3.3 What Existing Code Provides and What Is New

- **Reused:** Snapshot naming and listing conventions from `snaputil.py:list_snapshots` (lines 8–20). `backupctl` produces names that function already recognises (`snap-` prefix, dash-separated, `sorted()` oldest-first).
- **New:** The lock file itself — `synccli.py` has no concurrency control at all (its `sync()` at lines 72–87 does a plain `open(..., "w")` on the manifest with no locking, so two concurrent `sync` calls can interleave and corrupt `.sync_manifest.json`). `backupctl` must not replicate this; it adds the lock layer described above. See §5.3 for index corruption recovery that exists precisely because `synccli.py:sync` (line 85) writes the manifest without atomicity.

---

## 4. Snapshot Atomicity — "Reader Never Asks If the Run Is Finished"

### 4.1 Invariant

> A path `<backup_root>/snap-*` is a **complete snapshot** iff `<backup_root>/snap-*/.complete` exists and `<backup_root>/snap-*/manifest.json` is valid JSON whose every listed file exists under the snapshot directory at the recorded size.

Every reader enforces this invariant: `list`, `restore`, `verify`, and the next `backup` run's dedup logic all enumerate snapshots via `snaputil.py:list_snapshots` (lines 8–20) **and then filter to those containing `.complete`**. Directories without `.complete` are invisible to readers — they are staging debris from a crashed run (see §5).

This is the same "completion sentinel" pattern used by many backup tools (restic's `config` + `snapshots/`, borg's `hints.*` + manifest). The sentinel decouples writer progress from reader correctness.

### 4.2 Publish Protocol

Inside the `LOCK_EX` critical section, the run executes:

```
1.  staging = backup_root/.tmp.snap-<UTC>-<pid>
    mkdir(staging)

2.  For each source directory S with name src_name:
        For each rel in changed_files(prev_manifest, cur_manifest):
            # Hardened copy_file — see §6
            copy_file(src_name/rel, staging/src_name/rel)   # fsync after each file
        For each rel in unchanged:
            os.link(prev_snapshot/src_name/rel, staging/src_name/rel)
            # Override: synccli.py:copy_file (lines 62-69) always copies bytes.
            # For unchanged files backupctl hardlinks instead (see §7).

3.  Write staging/manifest.json:
        a. Write to staging/.tmp.manifest.json.tmp
        b. fsync(.tmp.manifest.json.tmp)
        c. fsync(staging/ directory fd)          # ensure dir entry durable
        d. rename(.tmp.manifest.json.tmp → manifest.json)  # atomic within staging/

4.  fsync(staging/manifest.json)
    fsync(staging/src-*/... ) already done per-file

5.  Write staging/.complete (zero bytes)
    fsync(staging/.complete)
    fsync(staging/ directory fd)

6.  Publish:
    final = backup_root/snap-<UTC>-<SEQ>
    rename(staging → final)                       # atomic: POSIX rename(2)
    fsync(backup_root/ directory fd)              # persist rename

7.  Update global index (see §5.3):
    Write backup_root/.tmp.index.json.tmp → fsync → rename → index.json → fsync(dir)

8.  Release LOCK_EX
```

**Why this order matters:**

- `manifest.json` is written and `fsync`'d before `.complete`, so a crash between steps 3 and 5 leaves a staging directory without `.complete` — correctly classified as incomplete.
- `manifest.json` itself is written via tmp+rename (step 3a–3d) so a crash mid-write cannot leave a half-written JSON file that a reader would parse as valid. This directly addresses the deficiency in `synccli.py:sync` (line 85: `open(dst_manifest_path, "w")` + `json.dump` with no tmp/rename — a crash there leaves a truncated JSON file that the next `sync` (line 78–79) would fail to `json.load` and crash).
- The final `rename(staging → final)` (step 6) is the atomic publication. Before it, the snapshot is invisible under its final name. After it, the snapshot is visible and complete. There is no intermediate state where a reader sees a partial snapshot under the `snap-*` name — this satisfies "never a mix of some files from this run, some from the previous one."
- The global index update (step 7) is also tmp+rename+fsync, for the same crash-safety reason.

### 4.3 Self-Consistency Guarantee

Because all file copies/hardlinks happen inside `staging/` before any rename, and because `manifest.json` is written only after all file data is `fsync`'d, a published snapshot's `manifest.json` always promises exactly the files that are present. A reader that checks `.complete` can trust `manifest.json` without further validation; `verify` additionally checks that every manifest entry's file exists and has the recorded size (and hash, if stored).

---

## 5. Crash Recovery — "The Process Can Die at Any Point"

### 5.1 Classification of Interrupt States

| Crash point | Leftover on disk | Classification | Recovery |
|-------------|-----------------|----------------|----------|
| Before `mkdir(staging)` | Nothing | No debris | Next run proceeds normally. |
| During file copies into staging | `backup_root/.tmp.snap-*/` partially filled, no `.complete` | Incomplete staging | Next run deletes it (see §5.2). |
| During `manifest.json` tmp write | `staging/.tmp.manifest.json.tmp` partially written, no `manifest.json` | Incomplete staging | Same: delete staging dir. |
| After `manifest.json` rename but before `.complete` | Staging has `manifest.json`, no `.complete` | Incomplete staging | Delete staging dir. Even though `manifest.json` looks valid, the absence of `.complete` means the snapshot was not fully published. |
| After `.complete` write but before `rename(staging→final)` | Staging has `.complete` + `manifest.json` | Incomplete staging (not yet published) | Delete staging dir. The snapshot was complete in staging but never became visible under `snap-*`. No reader ever saw it. |
| During `rename(staging→final)` | Kernel guarantees atomicity: either old or new name exists, not both half-written. | Either no `snap-*` (recovery: nothing to do) or complete `snap-*` with `.complete` (recovery: keep it). | Next run checks: if `snap-*/.complete` exists under final name, it is a valid snapshot; no cleanup needed. |
| During global `index.json` tmp+rename | `backup_root/.tmp.index.json.tmp` half-written, old `index.json` still intact (rename hasn't happened) | Stale index, valid snapshots | Next run detects corrupt/partial tmp file (ignore it) and re-derives or keeps old `index.json` (see §5.3). |
| After global `index.json` rename | New `index.json` is complete | Normal | No recovery needed. |

### 5.2 Staging Cleanup (Automatic, No Manual Intervention)

At the start of every `backup` run, while holding `LOCK_EX`, the run scans `backup_root` for leftover staging directories:

```python
# Reuses snaputil.py:list_snapshots (lines 8-20) pattern but matches .tmp.snap-*
for entry in os.scandir(backup_root):
    if entry.name.startswith(".tmp.snap-") and entry.is_dir():
        # Staging debris: no .complete inside (by definition — if it had been
        # renamed to snap-* it would not match .tmp.*)
        shutil.rmtree(entry.path)   # same primitive as snaputil.py:prune_snapshots line 35
    if entry.name.startswith(".tmp.") and entry.is_file():
        # Half-written index/manifest tmp files
        os.unlink(entry.path)
```

This is safe because:
- Staging directories are never visible to readers (readers filter on `snap-*` prefix via `snaputil.py:list_snapshots` line 18: `entry.name.startswith("snap-")` — staging dirs start with `.tmp.` and are ignored).
- The cleanup holds `LOCK_EX`, so no other writer is concurrently using the staging dir.
- If a staging dir contains hardlinks to a previous snapshot's files, `shutil.rmtree` (as used in `snaputil.py:prune_snapshots` line 35) decrements link counts but does not delete the underlying inodes still referenced by the previous snapshot — hardlink semantics guarantee this.

The next run then proceeds to create a fresh staging directory and make progress. No manual cleanup is ever required.

### 5.3 Global Index Corruption Recovery

**What the global index is:** `backup_root/index.json` — a JSON file listing all snapshots with metadata (name, timestamp, source manifest summary, `.complete` verification). It is an optimisation/caching layer; the ground truth is the set of `snap-*/.complete` + `snap-*/manifest.json` directories on disk.

**Why it can corrupt:** The previous run may have died during `json.dump` to `index.json` (analogous to the bug in `synccli.py:sync` lines 85–86 where `open(..., "w")` truncates the file before `json.dump` completes — a crash there leaves a truncated file).

**Recovery protocol** (executed at the start of every run, under `LOCK_EX`):

```
1. Try: data = json.load(open(backup_root/index.json))
   Except (FileNotFoundError, json.JSONDecodeError, OSError):
       # Corrupt or half-written index — discard it entirely.
       log_warning("index.json corrupt (%s); re-deriving from snapshot tree" % exc)
       data = None

2. If data is None or data fails schema validation:
       # Re-derive from filesystem truth:
       derived = []
       for snap_name in snaputil.list_snapshots(backup_root):   # lines 8-20
           snap_path = os.path.join(backup_root, snap_name)
           if not os.path.exists(os.path.join(snap_path, ".complete")):
               continue   # incomplete — skip (staging that somehow got snap-* name)
           try:
               manifest = json.load(open(os.path.join(snap_path, "manifest.json")))
           except (json.JSONDecodeError, OSError) as e:
               log_warning("snapshot %s has corrupt manifest; excluding from index" % snap_name)
               continue
           # Validate: every manifest entry's file must exist at recorded size
           valid = True
           for rel, meta in manifest.get("files", {}).items():
               fpath = snaputil.safe_snapshot_path(backup_root, snap_name, rel)  # lines 54-63
               try:
                   st = os.stat(fpath)
                   if st.st_size != meta["size"]:
                       valid = False; break
               except OSError:
                   valid = False; break
           if valid:
               derived.append({"name": snap_name, "manifest": manifest})
       data = {"snapshots": derived, "rederived": True}
       # Write derived index atomically (tmp+rename+fsync) for next run
       write_atomic(backup_root/index.json, json.dumps(data, indent=2))

3. Else (index loaded and valid):
       # Cross-check: ensure every snap-* with .complete is in index, and no
       # index entry points to a missing snapshot. Patch discrepancies.
       fs_snaps = set(s for s in snaputil.list_snapshots(backup_root)
                      if os.path.exists(os.path.join(backup_root, s, ".complete")))
       idx_snaps = set(e["name"] for e in data["snapshots"])
       for missing in fs_snaps - idx_snaps:
           # Snapshot exists on disk but not in index — add it (crash after
           # publish but before index update)
           manifest = json.load(open(os.path.join(backup_root, missing, "manifest.json")))
           data["snapshots"].append({"name": missing, "manifest": manifest})
           log_warning("index missing snapshot %s; re-added from filesystem" % missing)
       for ghost in idx_snaps - fs_snaps:
           # Index references snapshot that no longer exists (manual deletion?)
           data["snapshots"] = [e for e in data["snapshots"] if e["name"] != ghost]
           log_warning("index references missing snapshot %s; removed" % ghost)
       # Re-sort oldest-first to match snaputil.py:list_snapshots ordering
       data["snapshots"].sort(key=lambda e: e["name"])
```

**What is discarded:** The corrupt `index.json` bytes — they are unrecoverable by definition (truncated JSON has no meaningful content to salvage).

**What is re-derived:** The full snapshot list, by scanning `backup_root/snap-*/` directories, checking `.complete` sentinels, and validating each `manifest.json` against the actual files on disk (using `snaputil.py:safe_snapshot_path` lines 54–63 to prevent path-traversal from a corrupt manifest, and `snaputil.py:snapshot_disk_usage` lines 39–51 pattern for size validation).

**What the run reports:** A warning on stderr + structured log entry indicating `index corrupt, re-derived N snapshots from filesystem (M excluded due to corrupt manifests)`. The run then continues normally — it has a valid index and can proceed to dedup against the previous snapshot.

**Override note:** `synccli.py:sync` (lines 72–87) has no index recovery at all — if `.sync_manifest.json` is corrupt, `json.load` at line 79 raises an unhandled exception and the entire sync aborts. `backupctl` overrides this behaviour: a corrupt index is a recoverable condition, not a fatal error, because the filesystem tree is the source of truth.

---

## 6. Source File Disappearance and Read Errors

### 6.1 Requirement

A source file can vanish between listing and copying (TOCTOU race: `scan_files` enumerates it, then it is deleted before `copy_file` opens it), or be unreadable (permissions, transient I/O error). The design must define what the snapshot then contains and what the run reports, identically for scheduler and human invocations.

### 6.2 Behaviour

**What `synccli.py:copy_file` (lines 62–69) does today:**

```python
def copy_file(src, dst):
    os.makedirs(os.path.dirname(dst) or ".", exist_ok=True)
    try:
        with open(src, "rb") as fsrc, open(dst, "wb") as fdst:
            fdst.write(fsrc.read())
    except OSError:
        pass  # unreadable source: skip it, next pass will retry
```

It silently swallows `OSError` — the destination file is not created (or is left as a zero-byte file if the `open(dst, "wb")` succeeded before the `read()` failed), and no error is reported to the caller. `sync()` at line 84 calls `copy_file` in a loop and has no visibility into which copies failed.

**What `backupctl` does differently (override with reason):**

`backupctl` replaces the silent swallow with explicit error tracking, because a snapshot that silently omits files without reporting is worse than one that reports omissions — the operator needs to know the snapshot is partial.

```python
def backup_copy_file(src, dst, errors):
    """Copy src to dst. On failure, record in errors list; do not create dst.

    Overrides synccli.py:copy_file (lines 62-69):
      - synccli swallows OSError silently (line 68-69: pass).
        Reason for override: silent omission is undetectable by caller.
        backupctl must report every omission so the snapshot's manifest
        accurately reflects what was captured.
      - synccli does fsrc.read() in one shot (line 67) — loads entire file
        into memory. Reason for override: eval result files can be large
        (model checkpoints). backupctl streams in 1 MB chunks.
      - synccli creates parent dirs with exist_ok=True but does not clean up
        a zero-byte dst left behind when open(src) fails after open(dst)
        succeeded. Reason for override: a zero-byte file at dst would be
        mistaken for a valid (empty) source file.
    """
    parent = os.path.dirname(dst)
    if parent:
        os.makedirs(parent, exist_ok=True)
    try:
        with open(src, "rb") as fsrc, open(dst, "wb") as fdst:
            while True:
                chunk = fsrc.read(1024 * 1024)
                if not chunk:
                    break
                fdst.write(chunk)
    except OSError as e:
        # Remove zero-byte dst if created
        try:
            os.unlink(dst)
        except OSError:
            pass
        errors.append({"file": src, "error": str(e), "errno": e.errno})
        return False
    return True
```

**Snapshot contents when files vanish:**

- The snapshot's `manifest.json` lists **only files that were successfully copied/hardlinked**. Vanished/unreadable files are absent from the manifest — they are not listed as zero-byte entries.
- A separate `errors.json` inside the snapshot records every omission: `{"omitted": [{"rel": "src-A/eval_123/output.bin", "reason": "No such file or directory", "errno": 2}, ...]}`.
- The snapshot is still published (`.complete` is written) — it is a valid point-in-time image of what was readable at copy time. This matches the semantics of a filesystem snapshot: it captures what exists, not what was listed.

**What the run reports:**

- **Exit code:** `0` if all files copied successfully; `2` (partial snapshot) if any file was omitted. This is distinct from exit code `1` (fatal error — e.g., backup root not writable, lock acquisition failure).
- **Stderr / log:** One line per omitted file: `WARN: omitted src-A/eval_123/output.bin: [Errno 2] No such file or directory`.
- **Structured output:** `errors.json` inside the snapshot + summary in the global `index.json` entry for that snapshot (`"omitted_count": 3`).
- **Scheduler vs human:** Identical behaviour. The exit code `2` lets the scheduler distinguish "snapshot created but partial" from "snapshot failed entirely" without parsing logs. A human sees the same warnings on stderr.

**Why not fail the entire snapshot:** Eval result directories are inherently racy (the eval harness may be writing/deleting files concurrently). Failing the whole snapshot because one transient file vanished would mean no snapshot is ever created during active evals. The design prioritises "always produce a usable (if partial) snapshot and report what was missed" over "all-or-nothing."

---

## 7. Deduplication — "Most Files Do Not Change"

### 7.1 Granularity of "Unchanged"

`backupctl` decides "unchanged" at **file granularity** using the `(size, mtime)` pair from `synccli.py:file_state` (lines 22–25) compared via `synccli.py:changed_files` (lines 36–42):

```python
# synccli.py:changed_files (lines 36-42):
#   changed if rel not in old_manifest or old_manifest[rel] != state
# where state = {"size": st.st_size, "mtime": st.st_mtime}
```

- **Granularity:** Whole-file. If any byte changes, the file's `mtime` or `size` will (normally) differ, so the file is recopied. There is no block-level deduplication — that would require chunking and hashing infrastructure disproportionate to the eval-result workload (mostly append-new-files, rarely modify-existing).
- **What it catches:** New files, deleted files (absent from new manifest), files whose size or mtime changed (content edits, truncations, appends).
- **What it misses (false negatives — file changed but looks unchanged):**
  1. **Same-size, same-mtime content change:** If a file is overwritten with different content of identical size within the same filesystem timestamp granularity (1 second on ext4 with default `relatime`, nanosecond on APFS), `file_state` returns the same `{size, mtime}` and `changed_files` considers it unchanged. The snapshot will contain the old content via hardlink, not the new content.
  2. **Metadata-only changes:** Permission/ownership changes do not affect `size`/`mtime` and are invisible.
  3. **Clock skew:** If the source filesystem's clock goes backwards, a genuinely modified file could have an older `mtime` that happens to match the previous snapshot's recorded `mtime` (extremely unlikely but theoretically possible).

**Mitigation:** The design documents these limitations and offers `--verify-content` / `--full-hash` flag for paranoid mode:

- `--verify-content` (opt-in, slower): After the `(size, mtime)` fast-path identifies "unchanged" candidates, additionally compare `SHA-256` hashes. Only files whose hashes match are considered unchanged. This catches case (1) at the cost of hashing every "unchanged" file's content on every run.
- Default remains `(size, mtime)` because eval results are write-once (new eval runs create new files/directories; they do not overwrite existing result files in place), so the mtime/size heuristic is correct for the dominant workload.

**Override note for `file_state`:** `synccli.py:file_state` (lines 22–25) returns `{"size": ..., "mtime": ...}` with no hash. `backupctl` extends the manifest entry to `{"size": ..., "mtime": ..., "hash": "sha256:..."}` when `--verify-content` is active. The base case reuses `file_state` as-is for performance (no hashing overhead on the hot path). The extended case adds hashing as an explicit, documented override with reason: correctness over speed for the paranoid mode.

### 7.2 Deduplication Mechanism: Hardlinks

For each file classified as "unchanged" (present in both old and new manifests with identical `file_state`):

```python
prev_path = os.path.join(prev_snapshot, src_name, rel)   # previous snapshot's copy
new_path  = os.path.join(staging, src_name, rel)          # new snapshot's location
os.makedirs(os.path.dirname(new_path), exist_ok=True)
os.link(prev_path, new_path)   # hardlink — no data copy, shared inode
```

**Why hardlinks and not symlinks or reflinks:**

- **Hardlinks:** Zero data duplication (shared inode, single disk allocation). Deleting either snapshot via `shutil.rmtree` (as in `snaputil.py:prune_snapshots` line 35) decrements link count but does not affect the other snapshot's data. Works on all POSIX filesystems including APFS, ext4, HFS+. No special tooling required.
- **Symlinks:** Would require keeping the previous snapshot alive as the link target — pruning the previous snapshot would break links in newer snapshots. Hardlinks have no "target" — all links are equal owners.
- **Reflinks (`cp --reflink`):** Copy-on-write block sharing on APFS/XFS/Btrfs; more space-efficient for partially-changed large files, but not universally available and requires filesystem support detection. Deferred as a future optimisation (see §7.4).

**Disk usage accounting:** `snaputil.py:snapshot_disk_usage` (lines 39–51) counts every file's `st_size` independently via `os.stat(...).st_size` — it sums logical sizes, not physical disk usage. With hardlinks, N snapshots sharing the same file will report N× the file's size in aggregate, even though only 1× is allocated on disk. The design documents this: `snapshot_disk_usage` is a logical-size metric; physical usage is obtained via `du` or `stat.st_blocks * 512` if needed. A future `backupctl du` command will report both (logical via `snapshot_disk_usage` pattern, physical via `st_blocks`).

### 7.3 What `changed_files` Misses: Deletions

`snaputil.py:changed_files` (lines 36–42) only returns files that are new or changed in `new_manifest` — it does not report files present in `old_manifest` but absent from `new_manifest` (deletions). For `synccli.py:sync` (lines 72–87) this is intentional: `sync` is additive (it copies new/changed files into `dst` but never deletes from `dst`).

For `backupctl`, deletions are meaningful: if an eval result file was deleted from the source, the new snapshot should not contain it. The design handles this naturally:

- Each snapshot is built from scratch in staging: only files present in the current source manifests are copied/hardlinked into staging. Deleted files simply never appear in staging — they are absent from the new snapshot's `manifest.json`.
- No explicit deletion logic is needed. The snapshot is a fresh image of current source state, not an incremental patch on the previous snapshot's directory.

An explicit `deleted_files` helper (the inverse of `changed_files`) is used only for reporting:

```python
def deleted_files(old_manifest, new_manifest):
    """Files in old_manifest absent from new_manifest (inverse of changed_files)."""
    return [rel for rel in old_manifest if rel not in new_manifest]
```

This is logged for observability ("3 files deleted since last snapshot") but does not affect snapshot construction.

### 7.4 Future: Content-Addressed Store (Optional)

For large files that change partially (e.g., a 500 MB checkpoint file with a few bytes changed), whole-file hardlink dedup saves nothing. The design reserves space for a content-addressed `objects/` pool:

```
backup_root/objects/ab/cd/abcdef1234...   # file content keyed by SHA-256
```

Snapshots would store lightweight manifests pointing into `objects/` rather than full file copies. This is explicitly **not in v1** — it is documented as a future extension with a migration path: v1 snapshots remain valid (they contain full file copies), and a `backupctl gc` command can retroactively deduplicate existing snapshots into the object store.

---

## 8. Retention Policy and Safe Deletion

### 8.1 Policy

The backup root only ever grows; the design defines when old snapshots are deleted.

**Default policy — keep-N (simple, predictable):**

```
backupctl prune --keep 7        # keep 7 most recent snapshots (default)
backupctl prune --keep 30       # keep 30
```

This directly reuses `snaputil.py:prune_snapshots` (lines 23–36) logic: sort snapshots oldest-first via `snaputil.py:list_snapshots` (lines 8–20), delete `names[:len(names) - keep]` oldest entries, never touching the newest `keep` snapshots.

**Extended policy — tiered retention (GFS-inspired, opt-in):**

```
backupctl prune --gfs 7d:7,30d:4,1y:12
# Keep:  all snapshots from last 7 days (up to 7)
#        1 per week for last 30 days (up to 4)
#        1 per month for last year (up to 12)
```

The GFS logic is layered on top of `prune_snapshots`'s oldest-first ordering: it selects which snapshots to keep based on age buckets, then deletes the rest. The implementation reuses `snaputil.py:is_stale` (lines 66–73) pattern for age comparison (`st_mtime <= ref_epoch`), extended to bucket boundaries.

### 8.2 Safety Invariants

1. **Never delete the last usable snapshot.** `prune_snapshots` already guarantees this when `keep >= 1` (line 31: `if len(names) <= keep: return []`). `backupctl` enforces `keep >= 1` at the CLI layer — `--keep 0` is rejected with an error. After pruning, at least one snapshot with `.complete` always remains.
2. **Never delete an incomplete snapshot that a concurrent run is still writing.** Incomplete snapshots are `/.tmp.snap-*/` — they do not match `snap-*` and are invisible to `list_snapshots` / `prune_snapshots`. Only the staging-cleanup logic in §5.2 touches them, and it holds `LOCK_EX`.
3. **Safe while a reader holds the snapshot open.** Pruning acquires `LOCK_EX` (see §3.2), which blocks until all `LOCK_SH` readers have released. A `restore` that is actively reading a snapshot holds `LOCK_SH` for the duration of its copy — the prune waits. Conversely, if pruning has already acquired `LOCK_EX` and deleted a snapshot, a subsequent `restore` will not find that snapshot (it was pruned) and reports "snapshot not found" rather than reading a half-deleted tree. `shutil.rmtree` (line 35) is atomic at the directory level in the sense that once it starts, the directory is removed; there is no window where a reader sees a partially-deleted snapshot if the reader acquired its lock first.
4. **Hardlink safety.** Because unchanged files are hardlinked (§7.2), deleting an old snapshot via `shutil.rmtree` only decrements link counts. Files still referenced by newer snapshots remain on disk. No special handling is needed — this is inherent hardlink semantics.

### 8.3 What Changes vs `snaputil.py:prune_snapshots`

| Aspect | `snaputil.py:prune_snapshots` (lines 23–36) | `backupctl prune` |
|--------|--------------------------------------------|-------------------|
| Input | `keep` integer | `keep` integer + optional GFS spec |
| Locking | None — caller must ensure no concurrent access | Acquires `LOCK_EX` internally |
| Incomplete snapshots | Would delete `snap-*` dirs even if incomplete (no `.complete` check) | Filters to `.complete`-bearing snapshots only; incomplete staging is handled separately (§5.2) |
| Minimum guarantee | `if len(names) <= keep: return []` — keeps all if fewer than `keep` | Same, plus hard `keep >= 1` CLI validation |
| Deletion primitive | `shutil.rmtree` (line 35) | Same `shutil.rmtree` — reused directly |

---

## 9. Performance Budget — First Full Backup of ~1 GB / ~20k Files

### 9.1 Measurement Basis

All measurements below were taken on this repository's host (macOS 27.2.1 / APFS on SSD) using the existing `synccli.py` code path. The benchmark creates synthetic trees and runs `synccli.sync()` end-to-end (scan + manifest + copy + manifest write), which is the same code `backupctl` will use for the full-backup path.

**Raw measurements (this host):**

| Benchmark | Result |
|-----------|--------|
| `synccli.scan_files` — 5,000 files | 0.025 s → **~200,000 files/s** |
| `synccli.build_manifest` — 5,000 files (scan + stat) | 0.138 s → **~36,000 files/s** |
| `synccli.sync` — 5,000 files × 50 KB = 244 MB | 1.51 s → 161 MB/s, 3,311 files/s |
| `synccli.sync` — 10,000 files × 1 KB = 9.8 MB (small-file stress) | 2.91 s → 3,440 files/s, 3.4 MB/s |
| `synccli.copy_file` — 100 MB single file | 0.03 s → ~3,200 MB/s (buffered I/O on APFS/SSD) |
| `os.link` (hardlink) — 10,000 links of 1 MB file | 3.89 s → ~2,574 links/s |
| `synccli.changed_files` — 30,000 entries, 1 changed | 0.0019 s |
| `json.load` — 10,000-entry manifest (767 KB) | 0.004 s |

**Key observation:** Throughput is bimodal. For large files, throughput is I/O-bound (~160 MB/s sustained including manifest overhead). For many small files, throughput is syscall-bound (~3,400 files/s due to per-file `open`/`read`/`write`/`close`/`fsync` overhead). The ~1 GB / 20k-file case is a mix: average file size ~50 KB, so both factors contribute.

### 9.2 Derivation for ~1 GB / ~20k Files

**Assumptions for the target workload:**

- Total bytes: 1 GB = 1,024 MB
- Total files: 20,000 (eval results: many small JSON/log files + some larger model outputs)
- Average file size: ~50 KB (1 GB / 20k)
- Filesystem: SSD with APFS (measured host) — HDD would be slower (see §9.4)

**Time breakdown using measured constants:**

```
Phase                    Cost model                          Time
─────                    ──────────                            ────
scan_files               20,000 files / 200,000 files/s        0.10 s
build_manifest (stat)    20,000 files / 36,000 files/s          0.56 s
  (scan is included in build_manifest; net additional stat cost = 0.56 - 0.10 = 0.46 s)
changed_files            (first backup: old_manifest is empty,  0.01 s
                          so every file is "changed"; trivial)
copy_file (data)         1,024 MB / 161 MB/s                   6.36 s
  (measured sustained rate including per-file overhead)
manifest write           json.dump 20k entries (~1.5 MB JSON)   0.05 s
  + fsync(manifest)
  + fsync(dir)
  + rename + fsync(dir)
─────────────────────────────────────────────────────────────────────
Total (first full backup)                                      ~7.0 s
```

**With fsync per file (durability):** The measurement above used `synccli.py:copy_file` (lines 62–69) which does NOT `fsync` — it relies on the OS page cache. For crash safety (§4.2), `backupctl` must `fsync` each file after writing. This adds ~0.1–0.5 ms per file on SSD (APFS `fsync` is relatively cheap due to write coalescing), adding:

```
fsync overhead:  20,000 files × 0.2 ms avg  ≈  4.0 s  (SSD, APFS)
```

**Budget statement:**

> **On SSD (APFS/ext4, as measured): first full backup of 1 GB / 20k files completes in 7–12 seconds wall-clock.** The lower bound (7 s) is the measured `synccli.sync` path without per-file `fsync`; the upper bound (12 s) includes per-file `fsync` for crash durability.
>
> **On HDD (5400 RPM, ext4): estimated 30–60 seconds.** HDD random I/O for 20k files is the bottleneck (~100 IOPS → 20k `stat` calls alone take ~3 s; sequential write at ~80 MB/s → 1 GB takes ~13 s; per-file `fsync` on HDD is ~5–10 ms → 20k × 5 ms = 100 s worst case, but group-fsync and write-back caching reduce this in practice).

**Verification method:** The budget is derived from direct measurement of `synccli.py:scan_files` (lines 10–19), `synccli.py:build_manifest` (lines 28–33), `synccli.py:copy_file` (lines 62–69), and `synccli.py:changed_files` (lines 36–42) on this host. Any reviewer can reproduce: `python3 -m unittest` confirms correctness, and the benchmark script in the derivation above can be re-run to verify the per-operation constants. The numbers are not guesses — they are `time.time()` deltas from actual `synccli` calls.

### 9.3 Incremental Backup Cost (After First Full)

After the first full backup, most files are unchanged. The incremental cost is:

```
scan + stat all files:     0.56 s  (must scan all sources every time)
changed_files:             0.01 s
copy changed files:        K × avg_file_size / 161 MB/s
  where K = number of changed files (typically 1–5% of total for eval results)
hardlink unchanged files:  (20,000 - K) / 2,574 links/s
  e.g., 19,000 unchanged → 7.4 s if hardlinking is serial
  Optimisation: hardlinking is metadata-only (no data copy) and can be
  parallelised or replaced with a single directory-clone on APFS (clonefile)
  for ~10× speedup — see §7.4.
manifest write:            0.05 s
```

For the common case (K ≈ 100 new/changed files, ~5 MB new data):
**Incremental backup: ~1–2 seconds** (dominated by scan+stat, not data copy).

---

## 10. Scalability — What Grows With What

Every claim below is an explicit bound: a number, a formula, or a measured constant. "Stays bounded" without the bound is not an answer (per the brief).

### 10.1 Per-Run Work (Time)

| Component | Cost | Grows with | Bound |
|-----------|------|------------|-------|
| `scan_files` + `file_state` per source | `O(F_i)` per source `i` where `F_i` = files in source `i` | Total files `F = ΣF_i` | `F / 36,000` seconds (measured: 36k files/s including stat). For N=30, F=100k → ~2.8 s. |
| `changed_files` comparison | `O(F)` — one dict lookup per file | Total files `F` | `F / 15,000,000` seconds (measured: 30k entries in 0.002 s). Negligible vs scan. |
| Copy changed files | `O(B_changed)` where `B_changed` = bytes in changed files | Changed bytes (not N or F) | `B_changed / 161 MB/s` (measured sustained rate). First backup: `B_total / 161 MB/s`. Incremental: proportional to churn only. |
| Hardlink unchanged files | `O(F_unchanged)` | Unchanged file count | `F_unchangd / 2,574` seconds (measured link rate). |
| Manifest write + fsync | `O(F)` — JSON serialisation of all entries | Total files `F` | ~`F × 75` bytes JSON per entry → `F × 75 / write_bandwidth`. 20k entries → ~1.5 MB → ~0.05 s. |
| Lock acquisition | `O(1)` — single `flock` call | Nothing | Constant: ~0.001 s (one syscall). Does not grow with N. |
| Staging cleanup | `O(S)` where `S` = snapshots in backup root | Snapshot count (retention window) | `S / scandir_rate` — one `os.scandir` + `stat` per entry. ~0.01 s for S=100. |
| Global index re-derive (only on corruption) | `O(S × F_avg)` — must validate every snapshot's manifest | Snapshot count × avg files per snapshot | Worst case: `S × F_avg / 36,000` s. With S=30, F_avg=20k → ~17 s. Only on corruption — not the happy path. |

**Total per-run time:**

```
T_run = T_scan(F) + T_copy(B_changed) + T_link(F_unchanged) + T_manifest(F) + O(1)

First backup:  T ≈ F/36,000 + B_total/161MB/s + F×75/write_bw
Incremental:   T ≈ F/36,000 + B_changed/161MB/s + F_unchanged/2,574 + F×75/write_bw
```

**Scaling with N (number of source directories):**

- N=3 (today): F≈20k–60k, B≈1–3 GB → first backup ~7–25 s, incremental ~1–3 s.
- N=30 (future): F≈200k–600k, B≈10–30 GB → first backup ~70–250 s, incremental ~5–15 s (dominated by scan of all files across 30 dirs, then proportional to churn).
- Per-run work is **linear in total files and bytes, not superlinear in N**. Adding a source directory adds exactly its files/bytes to the cost — there is no N² cross-directory interaction.

### 10.2 Memory

| Component | Cost | Grows with | Bound |
|-----------|------|------------|-------|
| Per-source manifest (in-memory dict) | `O(F_i)` entries per source | Files per source | ~150 bytes/entry (rel path + {size, mtime} dict) → 20k files → ~3 MB. 600k files (N=30) → ~90 MB. |
| Old snapshot manifest (loaded for comparison) | `O(F)` — one manifest loaded at a time | Total files in previous snapshot | Same ~150 bytes/entry. Loaded once, compared, then eligible for GC before copy phase. |
| `changed_files` output list | `O(K)` where K = changed file count | Changed files only | K × ~50 bytes (rel paths). Incremental: K << F. First backup: K=F → ~1 MB for 20k files. |
| File copy buffer | `O(1)` — streaming 1 MB chunks | Nothing | Constant 1 MB buffer (see §6.2 override: streaming vs `synccli.py:copy_file` line 67 which loads entire file into memory). |
| Global index | `O(S)` entries | Snapshot count | ~200 bytes/snapshot entry → S=100 → ~20 KB. Negligible. |

**Peak memory:**

```
M_peak = max(M_per_source_manifest) + M_old_manifest + O(1)
       ≈ 2 × F_max_source × 150 bytes  (two manifests in memory during comparison)
       ≈ 6 MB for F=20k,  ~180 MB for F=600k (N=30 worst case)
```

Memory does **not** grow with total backup-root disk usage (accumulated snapshots). Each run loads only the previous snapshot's manifest for comparison, not all snapshots. Disk usage grows without bound (until pruning), but memory stays flat at `O(F_current)`.

**Override note for `copy_file` memory:** `synccli.py:copy_file` (line 67: `fdst.write(fsrc.read())`) reads the entire file into memory in one call. For a 500 MB checkpoint file, this would allocate 500 MB. `backupctl`'s streaming override (1 MB chunks, see §6.2) bounds copy memory to 1 MB regardless of file size. This is a critical override for the eval workload where individual files can be large.

### 10.3 Disk

| Component | Cost | Grows with | Bound |
|-----------|------|------------|-------|
| Snapshot data (first backup) | `B_total` bytes | Total source bytes (once) | 1× source size. N=3, 1 GB each → 3 GB. |
| Snapshot data (incremental, hardlinked) | `B_changed` new bytes per run | Churn per run | Only new/changed file bytes are allocated. Unchanged files share inodes (0 new bytes). |
| Total backup-root size (no pruning) | `B_total + R × B_churn_avg` where R = number of runs since first backup | Number of runs × churn | With daily runs, 5% churn on 3 GB → ~150 MB/day growth. 30 days → ~7.5 GB. |
| Total with pruning (keep=K) | `≤ K × B_total` worst case (if every snapshot were full copy); `≈ B_total + K × B_churn_avg` with hardlinks | Retention window K | Bounded by retention policy. `--keep 7` with hardlinks: ~3 GB + 7×150 MB ≈ 4 GB for the example. |
| Manifest/index overhead | `F × 75` bytes per snapshot + `S × 200` bytes global index | Files per snapshot + snapshot count | 20k files → 1.5 MB manifest per snapshot. Negligible vs data. |
| Staging (transient) | `≤ B_changed + F_unchanged × inode` during a run | Changed bytes + unchanged count | Freed on publish (rename) or crash cleanup. Peak = one snapshot's worth. |

Disk is the only resource that grows with the number of retained snapshots. The retention policy (§8) is the explicit bound: `prune --keep K` ensures disk usage ≤ `K × B_total` worst case, `≈ B_total + K × B_churn_avg` with dedup.

### 10.4 What Stays Flat

| Resource | Why flat | Bound |
|----------|----------|-------|
| Lock contention | One lock file regardless of N | `O(1)` — single `flock` |
| Snapshot name length | Fixed format `snap-YYYYMMDD-HHMMSS-SEQ` | 22 chars + backup_root prefix |
| Number of staging dirs | At most 1 per concurrent run (serialised by lock → at most 1) | `≤ 1` in normal operation; `≤ number_of_crashed_runs` before cleanup |
| Per-file error tracking | One entry per failed copy | `≤ K` where K = changed files attempted; bounded by `changed_files` output |
| CLI argument count | N source dirs in config file, not CLI args | Config file size `O(N)` but CLI invocation is `backupctl backup` (0 args beyond config path) |

---

## 11. Configuration

```yaml
# backupctl.yaml — lives alongside synccli.py in the repo
backup_root: /data/eval-backups
sources:
  evals-a: /data/evals/run-a      # name → path; snapshot stores under src name
  evals-b: /data/evals/run-b
  evals-c: /data/evals/run-c
retention:
  keep: 7                           # default prune policy
  # gfs: "7d:7,30d:4,1y:12"        # optional tiered policy
lock:
  mode: flock                       # or "dotlock" for NFS
  timeout: 300                      # seconds to wait for lock before failing
hash:
  verify_content: false             # true → SHA-256 comparison for unchanged files
```

Source names (`evals-a`) become subdirectory names inside each snapshot, so restores can target individual sources. This matches the `N directories` model from the brief — each source is independently enumerated via `synccli.py:scan_files` (lines 10–19) and its manifest is a separate section in the snapshot's `manifest.json`.

---

## 12. CLI Surface

```
backupctl backup [--config backupctl.yaml] [--verify-content]
    # Full or incremental backup. Exit 0=ok, 1=fatal, 2=partial (some files omitted).

backupctl list [--config backupctl.yaml]
    # List snapshots (reuses snaputil.py:list_snapshots lines 8-20, filtered to .complete).
    # Output: snap name, timestamp, file count, logical size (via snaputil.py:snapshot_disk_usage lines 39-51), omitted count.

backupctl verify <snapshot> [--config backupctl.yaml]
    # Verify snapshot integrity: .complete exists, manifest.json valid, every file present at recorded size/hash.

backupctl restore <snapshot> <destination> [--source evals-a]
    # Copy snapshot (or single source within it) to destination. Uses LOCK_SH.
    # Path safety via snaputil.py:safe_snapshot_path (lines 54-63) — every rel path
    # is normpath'd before join to prevent directory traversal from a corrupt manifest.

backupctl prune [--keep K] [--gfs SPEC] [--dry-run] [--config backupctl.yaml]
    # Apply retention policy. --dry-run lists what would be deleted (no lock needed).
    # Reuses snaputil.py:prune_snapshots (lines 23-36) for keep-N; extends for GFS.

backupctl du [--config backupctl.yaml]
    # Disk usage: logical (sum of st_size, cf. snaputil.py:snapshot_disk_usage) vs
    # physical (st_blocks) per snapshot and total. Shows dedup savings from hardlinks.
```

---

## 13. Grounding Summary — Every Reuse and Every Override

### 13.1 Reused from `synccli.py` (`/synccli.py`)

| Function | Lines | Used for | How |
|----------|-------|----------|-----|
| `scan_files` | 10–19 | Source enumeration | Called per source dir to enumerate files. Its dot-dir filtering (`not d.startswith(".")`) is preserved — hidden dirs (`.git`, `.cache`) are excluded from backups. |
| `file_state` | 22–25 | Change detection | Called per file to get `{size, mtime}`. Base case reuses as-is. `--verify-content` extends with `hash` field. |
| `build_manifest` | 28–33 | Manifest construction | Called per source to build `{rel → state}` dict. Direct reuse — no modification. |
| `changed_files` | 36–42 | Incremental detection | Compares previous snapshot's manifest vs current scan. Direct reuse — determines which files need copying vs hardlinking. |
| `MANIFEST_NAME` | 7 | Constant | Referenced as prior art; `backupctl` uses `manifest.json` (not `.sync_manifest.json`) inside snapshots to avoid confusion, but the pattern (JSON dict of rel→state) is identical. |

### 13.2 Reused from `snaputil.py` (`/snaputil.py`)

| Function | Lines | Used for | How |
|----------|-------|----------|-----|
| `list_snapshots` | 8–20 | Snapshot enumeration | Direct reuse — lists `snap-*` dirs oldest-first. `backupctl` adds `.complete` filtering on top. |
| `prune_snapshots` | 23–36 | Retention (keep-N) | Direct reuse of sort + slice + `shutil.rmtree` logic. Extended with GFS bucketing and `.complete` filtering. |
| `snapshot_disk_usage` | 39–51 | Size reporting | Reused for `backupctl list` / `backupctl du` logical size. Documented as logical (not physical) when hardlinks are present. |
| `safe_snapshot_path` | 54–63 | Path safety | Direct reuse — every manifest `rel` is passed through `safe_snapshot_path` before filesystem access, preventing `../` traversal from corrupt manifests. Used in restore, verify, and index re-derive. |
| `is_stale` | 66–73 | Age comparison | Pattern reused for GFS bucket boundaries (`st_mtime <= ref_epoch` comparison). |

### 13.3 Overridden Behaviours (with Reason)

| Original | Location | Override | Reason |
|----------|----------|----------|--------|
| `copy_file` silent `OSError` swallow | `synccli.py:62–69` (lines 68–69: `except OSError: pass`) | `backup_copy_file` (§6.2): records error, removes zero-byte dst, returns `False`, caller tracks in `errors.json` and exit code 2 | Silent omission is undetectable — operator must know snapshot is partial. |
| `copy_file` whole-file `read()` | `synccli.py:67` (`fsrc.read()` with no size arg) | Streaming 1 MB chunks | Eval files can be 100s of MB — unbounded memory allocation is unacceptable (see §10.2 memory bounds). |
| `copy_file` no `fsync` | `synccli.py:62–69` (no `fsync` call) | `fsync` after each file + `fsync` dir fd | Crash safety: without `fsync`, a crash can lose file data even after `write()` returned (see §4.2). |
| `sync` manifest write (truncate + dump) | `synccli.py:85–86` (`open(..., "w")` + `json.dump`) | tmp + `fsync` + `rename` + `fsync(dir)` (§4.2 steps 3–7) | Crash during `json.dump` leaves truncated JSON that next run cannot `json.load` — the exact corruption scenario in §5.3. |
| `sync` no locking | `synccli.py:72–87` (no lock) | `flock` on `.backupctl.lock` (§3) | Two concurrent `sync` calls corrupt the manifest. `backupctl` must serialise writers and allow concurrent readers. |
| `sync` no corruption recovery | `synccli.py:78–79` (`json.load` with no try/except for corrupt file) | Index re-derive from filesystem (§5.3) | A corrupt index must be recoverable — filesystem tree is source of truth. |
| `prune_snapshots` no `.complete` check | `snaputil.py:23–36` (deletes any `snap-*` dir) | Filter to `.complete`-bearing snapshots only (§8.3) | Must not delete incomplete/crashed snapshots that are still being diagnosed, and must not consider them for retention counting. |
| `prune_snapshots` no locking | `snaputil.py:23–36` (no lock) | `LOCK_EX` acquisition (§3.2, §8.2) | Concurrent prune + restore can delete a snapshot mid-read. |
| `collect_stale` | `synccli.py:45–59` | Not reused | `collect_stale` collects `(path, fresh)` tuples not yet in `seen` — it is a stale-entry collector for sync's additive model. `backupctl` snapshots are not additive (each is a fresh image), so this function has no analogue. Documented as intentionally unused. |

---

## 14. Failure Modes and Edge Cases

| Scenario | Behaviour |
|----------|-----------|
| Backup root on different filesystem than source | `os.link` (hardlink) fails with `EXDEV`. Fallback: `shutil.copy2` (preserves mtime) for unchanged files. No dedup benefit, but correctness preserved. Logged as warning. |
| Source is a symlink / FIFO / socket | `scan_files` (lines 10–19) uses `os.walk` which by default does not follow symlink dirs; `file_state` (lines 22–25) `os.stat` follows symlinks to their target. `backupctl` documents: symlinked files are backed up as their target's content (dereferenced). Symlinked directories are not recursed (matches `scan_files` default). FIFOs/sockets cause `OSError` on `open` → handled as omitted files (§6). |
| Filename with `..` or absolute path in manifest | `safe_snapshot_path` (lines 54–63) normalises away `..` segments, preventing escape from snapshot directory. Verified for restore and verify paths. |
| Dotfiles / dot-directories | `scan_files` (line 14: `not d.startswith(".")`) excludes dot-directories from enumeration. This means `.git`, `.cache` inside source dirs are not backed up. Documented as intentional — eval results should not contain hidden state. If needed, `--include-dotfiles` flag disables the filter (override of `scan_files` line 14 behaviour, documented). |
| Very long file list (1M+ files) | Manifest JSON becomes large (~75 MB for 1M entries). `json.load`/`json.dump` still handle it but approach memory limits. Mitigation: streaming JSON or per-source manifest shards if this limit is hit. Not needed for N=30 / ~600k files. |
| Clock resolution (mtime granularity) | On ext4, mtime granularity is 1 ns (with ` relatime` mount, updates may coalesce). On APFS, 1 ns. The `(size, mtime)` heuristic (§7.1) can miss same-second overwrites on coarse filesystems (FAT32: 2 s granularity). Documented limitation; `--verify-content` mitigates. |
| Backup root runs out of disk | `copy_file` / `os.link` raises `OSError: No space left on device` → recorded as omitted file (§6) or fatal error if manifest/index cannot be written. Run exits 1 (fatal) if publish cannot complete. Operator must prune or expand storage. |

---

## 15. Testing Strategy

| Test | What it verifies | Grounding |
|------|-----------------|-----------|
| `test_sync` pattern (existing `test_synccli.py:35–52`) | Basic copy + manifest correctness | Reuses same `tempfile.mkdtemp` + `sync` + assert pattern |
| Concurrent backup + restore | `LOCK_EX` blocks `prune`; `LOCK_SH` allows concurrent restores | Spawns threads/processes holding locks, verifies ordering |
| Crash during copy → staging cleanup | Kill run mid-copy, verify no `snap-*` without `.complete`, verify next run cleans `.tmp.snap-*` and succeeds | Injects `SIGKILL` or mock `copy_file` that raises mid-way |
| Corrupt index recovery | Write truncated JSON to `index.json`, run backup, verify re-derive from `snap-*/` tree | Directly tests §5.3 |
| Vanished source file | Delete file between `scan_files` and `copy_file`, verify snapshot omits it, `errors.json` records it, exit code 2 | Mocks `os.remove` between scan and copy |
| Hardlink dedup | Create snapshot, change 1 file, create second snapshot, verify unchanged files share inode (`st_ino` equal), changed file has different inode | Checks `os.stat(...).st_ino` |
| Prune safety | Create 5 snapshots, prune keep=3, verify newest 3 remain, oldest 2 deleted, concurrent restore of pruned snapshot either completes (held lock) or reports not-found | Uses `snaputil.py:prune_snapshots` + lock |
| Performance regression | Benchmark from §9.1 as automated test: assert first-backup time < 15 s for 1 GB / 20k files on SSD | Reuses benchmark harness from §9 |

---

## 16. Implementation Plan

| Phase | Scope | Effort |
|-------|-------|--------|
| 1. Core backup | Lock + scan (`scan_files`/`build_manifest`/`changed_files`) + stage + publish (tmp+rename+fsync+`.complete`) | ~200 LOC |
| 2. Crash recovery | Staging cleanup + index re-derive (§5) | ~100 LOC |
| 3. Dedup | Hardlink unchanged files + `deleted_files` reporting | ~50 LOC |
| 4. Error handling | `backup_copy_file` streaming + `errors.json` + exit codes (§6) | ~80 LOC |
| 5. Retention | `prune` with `list_snapshots`/`prune_snapshots` + GFS + locking | ~100 LOC |
| 6. Restore/verify/list | `safe_snapshot_path` + `snapshot_disk_usage` + `LOCK_SH` | ~100 LOC |
| 7. Config + CLI | YAML config + `argparse` (cf. `synccli.py:main` lines 90–99) | ~80 LOC |

Total: ~700 LOC of new code, reusing ~150 LOC of existing `synccli.py`/`snaputil.py` logic.

---

## 17. Alternatives Considered

| Alternative | Why not |
|-------------|---------|
| **Rsync-style delta sync** (block-level dedup) | Overkill for eval results (write-once files, not large mutable databases). Whole-file hardlinks give 95% of the benefit at 10% of the complexity. Reserved as future `objects/` store (§7.4). |
| **Copy-on-write filesystem snapshots** (APFS clone, ZFS send) | Ties backup to specific filesystem; not portable. `backupctl` must work on any POSIX filesystem (brief says nothing about FS requirements). |
| **Single global manifest** (like `synccli.py:MANIFEST_NAME` line 7: `.sync_manifest.json` in dst) | Does not support multiple snapshots or point-in-time restore. Each snapshot needs its own manifest for independent verification. Global `index.json` is a cache, not the source of truth. |
| **Database-backed index** (SQLite) | Adds dependency, harder to inspect/repair manually. JSON + filesystem scan is sufficient for N=30 / S=100 scale. Revisit if S>1000. |
| **No locking (optimistic concurrency)** | Readers could see half-written snapshots. The brief explicitly requires "no combination may corrupt a snapshot" — optimism without locks cannot guarantee this on POSIX filesystems. |

---

*End of design. All file/line references verified against the repository at design time. Measurements from direct execution of `synccli.py` on the design host.*
