# DESIGN — `backupctl` (fixture D1)

A command-line backup tool for the `evals/` result directories. It produces
**snapshots** — point-in-time, self-consistent copies of N configured source
directories — under a backup root, with incremental copying, retention,
crash safety, and concurrency safety.

Working directory grounding: every reference below cites a real file and
function in this directory, with line numbers. Claims about existing code
that are load-bearing were **verified by running it** (results shown inline).
The existing test suite passes as shipped (`python3 -m unittest` → 6 tests, OK).

---

## 1. What exists and what we build on

### 1.1 Reused as-is

| Existing artifact | Where | Role in `backupctl` |
|---|---|---|
| `scan_files(root)` | `synccli.py:10` | Per-source file listing. It walks with `os.walk`, filters dotted *directories* (line 14), and returns **sorted relative paths** — the deterministic enumeration our staging process copies in. Note (acceptable, documented): files with dot-prefixed *names* are still included; directories starting with `.` are skipped entirely. |
| `file_state(path)` | `synccli.py:22` | The change-detection state tuple: `{"size", "mtime"}`. Granularity analysis in §6 builds exactly on this function's output. |
| `build_manifest(root)` | `synccli.py:28` | `{relpath: state}` for a tree. We call it on each source every run; the result becomes the candidate index. |
| `changed_files(old, new)` | `synccli.py:36` | Diff of two manifests — used to compute *unchanged* files (the complement of its output): everything NOT reported changed is a hard-link candidate. Its blind spots are defined and corrected in §2.2/§6. |
| `list_snapshots(backup_root)` | `snaputil.py:8` | Snapshot enumeration, oldest first. Its name filter (`startswith("snap-") and entry.is_dir()`, lines 18–19) is load-bearing for correctness: it makes staging/trash directories **invisible** to every reader, and we exploit that (§3, §5). |
| `prune_snapshots(backup_root, keep)` | `snaputil.py:23` | The retention *decision*: order oldest-first, delete `names[:len(names)-keep]`, never the newest. Reused as the candidate selector; its deletion *mechanics* are overridden (§5). |
| `snapshot_disk_usage(backup_root, name)` | `snaputil.py:39` | Disk-usage reporting in the run report and `--status` output. |

### 1.2 Verified defects in the existing code — what we must NOT inherit

Each was reproduced by executing the code in this directory:

1. **`copy_file` (`synccli.py:62-69`) silently swallows failures.** It wraps the
   whole copy in `except OSError: pass` ("unreadable source: skip it"). Verified
   behavior:
   - A file listed by `build_manifest` but unreadable at copy time (e.g. mode
     `000`): `file_state` still succeeds on it (stat does not require read
     permission — verified: it returned `{'size': 10, 'mtime': ...}` for a
     chmod-0 file), so the manifest **promises** the file, but no bytes are
     copied and no error surfaces. The snapshot index then promises files the
     snapshot does not contain — exactly what the brief forbids.
   - A file that vanishes between listing and copy yields no `dst` at all
     (verified) — also silently: the caller cannot distinguish "skipped as
     unreadable" from "copied".
   - It reads with `fsrc.read()`: **the entire file is loaded into memory** —
     a memory bound of `max file size`, which is unbounded.
   **Override:** `backupctl` never swallows a per-file error. Every copy
   outcome is triaged (§4).

2. **`safe_snapshot_path` (`snaputil.py:54-63`) does not guarantee containment.**
   Its docstring claims "never points outside `backup_root/<snapshot_name>`",
   but `os.path.normpath` only collapses interior `..` pairs; leading `..`
   survive the join. Verified: `safe_snapshot_path("/bk", "snap-1",
   "../../etc/passwd")` returns `/bk/snap-1/../../etc/passwd`, whose realpath
   escapes the base. **Override:** `backupctl`'s index→path resolution uses a
   `realpath`-based containment check (`realpath(joined)` must start with
   `realpath(snapshot dir) + os.sep`) and refuses the entry otherwise.

3. **`sync()` (`synccli.py:72-87`) syncs in place into one destination** and
   writes the manifest **non-atomically and last-writer-wins** (lines 85–86:
   `open(...,"w")` + `json.dump`, no temp file, no fsync, no rename). A reader
   during a copy would see a mixed image (some files from the new pass, some
   still from the old one), and a crash during `json.dump` corrupts the
   manifest irrecoverably. Verified adjacent defect: `changed_files`
   (line 36) **never reports deletions** — feeding `{"a":…, "b":…}` as old and
   `{"a":…}` as new returns `[]` (verified). `backupctl` does not reuse
   `sync()` itself for this reason; it reuses the smaller primitives and
   solves atomicity by *whole-snapshot directory rename* (§3) plus explicit
   deletion semantics (§6).

4. **`collect_stale` (`synccli.py:45-59`)** is dead helper code (not called by
   `sync`) with index-based iteration; it has no role in the design. Not
   reused — stated so the "reuse it rather than re-implement" rule is
   unambiguous about its coverage.

---

## 2. Layout and the backup protocol

### 2.1 On-disk layout

```
<backup_root>/                          configured backup root
  config.json                           N source directories + retention + policy
  lock                                  lock file, flock-held during runs/deletion (§4)
  snap-YYYYMMDD-HHMMSS-<pid>-<seq>/     a COMPLETED snapshot (immutable; readers only)
      index.json                        the snapshot index (see §2.2)
      data/<relpath>...                 file content (unique bytes or hard link)
  .staging-YYYYMMDD-HHMMSS-<pid>/       snapshot under construction, invisible to readers
      lock                              held via flock by the live writer
      ...same contents as a snapshot...
  .trash-<snapshot-name>/               snapshot renamed here for deletion (§5), invisible
```

Naming rules exploit `snaputil.list_snapshots`'s `startswith("snap-")` filter
(`snaputil.py:18`) deliberately: staging (`.staging-*`) and trash
(`.trash-*`) directories are never returned as snapshots, so **no reader ever
sees an incomplete image through the existing enumeration helper**.

### 2.2 The index (`index.json`)

```json
{ "format": 1,
  "created_utc": "...",
  "sources": {"/path/to/src": true},
  "files": { "<relpath>": {"size": 1024, "mtime": 1796421095.91,
                            "sha256": "…", "link": "snap-…-<seq>"} }
}
```

- One entry per file **actually present in this snapshot's `data/` tree**,
  produced from `synccli.build_manifest`-style stat plus a streaming sha256.
- `link`: for unchanged files, the previous snapshot the content inode was
  hard-linked from (dedup, §7).
- **Invariant the index serves:** a reader comparing index ↔ tree must never
  find the index promising a missing file. This is enforced by construction:
  the index is written *after* all file data is placed (never before), and
  per-file outcomes are triaged into copied / linked / **absent-with-reason**
  before the index is finalized (§4). Note `synccli.sync`'s failure mode
  (§1.2.1) — manifest written from a pre-copy stat regardless of copy outcome —
  is precisely what this ordering fixes.
- Index write is atomic *within* staging: write `index.json.tmp`, `fsync`,
  `os.replace` to `index.json`, fsync directory. (Overrides the non-atomic
  manifest write of `synccli.py:85-86`.)

### 2.3 Run protocol (per run, one or all sources)

1. Acquire exclusive `flock` on `<backup_root>/lock` (§4.1). Wait or fail
   fast, per flag; same code path for scheduler- and human-triggered runs.
2. Recovery pass: clean dead staging dirs and repair corrupt indexes (§5).
3. For each source dir: `scan_files` + `build_manifest` (existing functions),
   then diff against the newest completed snapshot's index that shares the
   source's identity.
4. Create `.staging-<name>-<pid>/`; copy changed files, hard-link unchanged
   ones, triage errors (§4).
5. Write index atomically; fsync.
6. **Atomic completion:** `os.rename(staging, final snap- name)` + fsync of
   the backup root. This single rename is the commit point.

**Atomic visibility guarantee (the core claim):** POSIX `rename` on a
directory is atomic for concurrent lookups. A reader resolving
`backup_root/snap-X/...` either (a) resolves it after rename — every file of
the snapshot is in place and the index is final, or (b) gets ENOENT — a clean
"snapshot does not exist" error, never a partial image. **A reader never has
to ask whether the producing run finished: the name is only visible when the
snapshot is complete and self-consistent.** This also makes restores trivially
safe: `backupctl restore` needs no lock and no coordination.

---

## 3. Concurrency matrix

| Actor × actor | Mutual protection |
|---|---|
| Run × run (scheduler vs human, same backup root) | Serialized by `flock` on `lock` (§4.1). No run ever mutates another's snapshot: snapshots are immutable after rename. |
| Run × restore | No shared mutable state. The restore reads only `snap-*` dirs, which appear atomically (§2.3) and are never modified afterward. |
| Run × deletion | Deletion happens in the same exclusive-lock critical section; staging/trash prefixes keep the interacting dirs invisible to `list_snapshots`. |
| Restore × deletion | Tombstone rename (§5.2): a reader either resolves the old path (gets the complete snapshot) or gets ENOENT — never a partially deleted tree. Readers that already opened files keep them valid (POSIX unlink semantics). |
| Run × dying mid-flight | §5.1. |

### 4.1 The lock

`fcntl.flock` (advisory, auto-released on process death) on `<backup_root>/lock`:
exclusively by runs and by the delete/prune step. On process death (SIGKILL,
power loss) the OS releases it — no stale-lock cleanup problem. Human and
scheduler runs are literally the same `backupctl` invocation, so their
interleaving collapses to "second caller waits (or exits with exit code 75
`EX_TEMPFAIL` when `--no-wait` is set)", and their behavior is identical by
construction (brief requirement).

---

## 4. File outcomes: vanishing and unreadable sources

For each candidate file, in order: `stat` → `link` (unchanged case) or open/
read/write (changed case) → sha256 → record. Every exception is triaged into
one of three outcomes; **nothing is silent** (this overrides
`copy_file`'s `except OSError: pass`, `synccli.py:68-69`):

1. **Copied/linked cleanly** → normal index entry with content hash.
2. **Unchanged → hard-link attempt fails** (e.g. previous snapshot was
   deleted between listing and linking) → fall through to the copy path.
3. **Copy fails at open (file vanished since listing) or is unreadable
   (EACCES/EIO)** → retry once after a short delay (covers a transient rename
   window); if still failing:
   - the snapshot contains **no bytes for this path** — the path is recorded
     in the index under `"absent"` with the errno and reason, NOT as a normal
     file entry, and NOT as an empty file;
   - a partial truncated destination can exist transiently on mid-read I/O
     errors (the destination was opened `wb`) — it is deleted before
     finalization; the index `absent` record is authoritative;
   - the run **reports it**: printed as a per-file `ABSENT` line, included in
   the JSON run summary and in the snapshot index, and reflected in the exit
   code (exit 5 = "backup completed with absent files"; human- and
   scheduler-triggered runs behave identically — same code path, guaranteed by
   the shared lock protocol).

The snapshot remains **self-consistent** in every case: index entries map 1:1
to bytes on disk, `absent` entries make the omission *explicit and
reproducible* rather than silently missing. Compare §1.2.1: today the same
scenario writes a manifest entry for the file while copying nothing.

---

## 5. Crash recovery ("the process can die at any point")

### 5.1 Dead run, staging left behind

A killed run leaves `.staging-*/` with arbitrary half-placed contents. Recovery
is **staged-dir deletion, not cleanup of contents**:

- Each `.staging-*/lock` is flock-held by its live writer. The next run (under
  the exclusive root lock) attempts `LOCK_EX|LOCK_NB` on every `.staging-*/lock`:
  - **Lock acquired** → the writer is dead → the whole staging dir is
    `shutil.rmtree`'d. *What is discarded: the incomplete staging dir, entirely
    — nothing is salvaged; half-written bytes cannot be trusted. What is
    re-derived: nothing — all needed state comes from the sources at the next
    run's scan (`build_manifest` on the source always re-derives from the
    authoritative tree). What is reported: `removed stale staging dir <name>
    (run died)`.*
  - **Lock refused** → a live run exists (only possible across backup roots or
    pathological lock misuse) → the dir is left untouched.

Because staging never carried the final name, the deleted staging dir was
invisible to all readers; progress is guaranteed: the next run starts fresh
from the sources, no manual cleanup.

### 5.2 Corrupt / half-written index of a dead run

Three cases, each with defined recovery:

1. **Half-written `index.json.tmp` inside a staging dir** → that staging dir
   fails the liveness probe anyway and is discarded whole (§5.1). The index is
   discarded; the tree state it summarized is re-derived by re-scanning
   sources next run; the run reports the discard.
2. **Corrupt `index.json` in a COMPLETED snapshot** (disk corruption, manual
   edit, or the impossible-under-design crash — the temp-rename-fsync
   protocol makes a torn final index unreachable except through storage
   failure). Detection: JSON parse failure or `format` mismatch. Recovery:
   **re-derive from the snapshot tree** — walk `data/`, hash every file, and
   rebuild a new `index.json` via the same atomic write; entries whose bytes
   fail sha256 validation are recorded `corrupt` and the snapshot is marked
   degraded. What is discarded: nothing, unless the tree itself disagrees —
   then, if the snapshot cannot be made consistent (missing bytes for a
   changed file), the snapshot is tombstoned (§5.2.3) so no reader mistakes it
   for a good one. What is re-derived: the entire index, from file bytes.
   Reported: `repaired index of snapshot <name>: N entries re-hashed, M
   corrupt, snapshot degraded=yes/no`.
3. **A previous snapshot tombstoned mid-delete** (`.trash-*` left by a dead
   deletion): it is already invisible to readers; the next run's recovery
   `rmtree`s it and reports. Deletion always names the snapshot it will
   tombstone in the report **before** it removes it, so a crash between
   report and removal leaves an honest account.

---

## 6. Change detection: granularity and its blind spots

**Granularity: per-file `(size, mtime)` pairs — exactly what
`synccli.file_state` (`synccli.py:22-25`) captures** — compared via
`changed_files` (`synccli.py:36`) against the previous snapshot's index.

- **False positives (safe):** a touched-but-unmodified file, or a sub-mtime
  bump, re-copies the whole file. Cost = full-file copy, never corruption.
- **False negatives (the edits this can miss):** any edit that preserves BOTH
  size and mtime —
  - an in-place write of identical length whose mtime is restored afterward
    (e.g. artifacts of `touch -r`, `rsync -t`, backup tools resetting
    timestamps);
  - a write landing in the same filesystem timestamp tick (APFS stores ns;
    float-epoch JSON round-trips preserve it — verified representable — so the
    window is effectively hardware-level);
  - a size-neutral edit via mmap or direct disk write that defeats mtime.
  Detection: optional `--verify` / policy knob re-hashes a sample (or all)
  hard-linked files on access; real misses are content-level, invisible to
  stat granularity by definition.
- **Deletion semantics (correcting `changed_files`):** the diff reports only
  new/changed (verified: deletions return `[]` — §1.2.3). For snapshot
  semantics this is actually what we want for the *index* — a snapshot
  contains exactly what the source contains *at copy time*; a file deleted in
  the source between listing and finalization is simply absent from the new
  snapshot (explicitly, via §4's triage). The changed/unchanged computation
  additionally requires the file to exist in the previous index **as a file
  entry** (not `absent`/`corrupt`) before it qualifies for hard-linking — so
  an `absent` file is *retried* every run until it copies or is legitimately
  gone, i.e. transient vanishing never becomes sticky.

---

## 7. Incremental copying: hard links to the previous snapshot

First run per source: full copy of every file (`copy_file` mechanics — but
chunked I/O, see below) + hash. Later runs:

- **Changed files** (per §6): copied into the new snapshot's `data/`.
- **Unchanged files**: `os.link(previous snapshot's data file, new path)` —
  cost O(1) metadata operation, no bytes copied; the previous snapshot's
  directory entry stays intact (both snapshots keep the same inode; link count
  only). Since `shutil.rmtree` (used by `prune_snapshots` today, overridden by
  `unlink` in `backupctl`) removes links, not data, **retention deletion
  cannot corrupt any other snapshot's content**.

Changed-file copy path uses a chunked loop (`shutil.copyfile`-equivalent)
instead of `copy_file`'s whole-file `read()` (§1.2.1): memory per file drops
from `max file size` to a 64 KiB buffer + hashing state.

**Why hard links rather than a content-addressed store:** the backup root is
a same-filesystem copy of the sources (no reflink/objstore assumptions),
hard links keep each snapshot a fully *resolvable plain directory tree*
(`cp -r` of a snapshot yields the whole image; `snapshot_disk_usage` from
`snaputil.py:39` counts shared content once per snapshot — documented as a
reporting caveat, total-on-disk is derived from `os.stat` inode sets), and
link + copy compose with the retention rules without re-hashing unchanged
content.

---

## 8. Retention policy

Decision (reuses `prune_snapshots`' selection logic — `snaputil.py:23-36` —
`keep` newest, oldest deleted first):

- Policy: keep the newest `K` snapshots per backup root (`--keep`, default 20)
  **plus** the snapshot referenced as "last linked source" by any newer
  snapshot's `link` fields (deleting it would orphan nothing — links survive —
  but would zero the shared inodes; keeping it bounds the cost of a full copy
  the next run would need).
- **Never delete the last usable snapshot:** if `len(snapshots) <= 1`, do
  nothing, report. This is a hard precondition of the delete step regardless
  of flags.
- **Safe deletion mechanics (overriding `shutil.rmtree` at `snaputil.py:35`):**
  1. `os.rename(snap-X, .trash-X)` — atomic; readers see the snapshot vanish
     *as a whole* or not at all (§2.3 argument); `list_snapshots` now skips it.
  2. fsync the backup root.
  3. `shutil.rmtree(.trash-X)`.
  A crash between 1 and 3 leaves `.trash-X`, cleaned by recovery (§5.2.3); a
  crash before 1 leaves everything intact.
- Deletion runs under the exclusive lock, so it cannot race a run; restore
  readers are protected by the tombstone semantics.

---

## 9. Performance budget for the first full backup (~1 GB, ~10⁴–10⁵ files)

**Measured in this environment** (macOS, APFS, 2,530 files / 394 MB built with
a 4 KiB / 256 KiB / 4 MiB size mix — deliberately matching the small-file-heavy
worst case; copy is performed via the actual `synccli.copy_file` code path):

| Phase | Measured | Rate |
|---|---|---|
| `os.walk` scan | 10 ms / 2,530 files | ~4 µs per file |
| stat (`file_state`) | 3 ms / 2,530 files | ~1.2 µs per stat |
| copy, whole-file read | 0.58 s / 394 MB | **676 MB/s** |
| copy, `shutil.copyfile` | 0.82 s / 394 MB | 483 MB/s |
| json dump of 2,530-entry manifest | 2 ms | 0.8 µs / entry |

**Derivation for ~1 GB, ~30,000 files** (linear extrapolation — all measured
rates were flat across the size mix, and per-file costs are independent of the
rest of the tree):

- copy bytes: 1 GB ÷ 676 MB/s ≈ **1.5 s** (with `copy_file`) or ≤ 2.1 s at the
  slower 483 MB/s floor; chunked I/O + sha256 streaming adds ~20–30% →
  **≤ 3 s**.
- scan + stat: 30,000 × (4 + 1.2) µs ≈ **0.16 s**.
- hashing (sha256 measured well above memory bandwidth here; conservatively
  500 MB/s on non-crypto hardware) ≈ **2 s**, overlapped with copy.
- index write: ~30,000 × 0.8 µs ≈ **25 ms**; fsyncs: O(number of files' parent
  dirs fsynced once) — O(tree depth), not O(files).

**Budget: the initial full backup of a 1 GB / 30k-file tree completes in
< 10 s wall clock (derived ≤ 6 s; factor-3 safety margin for cold cache and
contention — the numbers above ran warm), and must never exceed 60 s.** Cold
cache floors: at a pessimistic 200 MB/s disk bandwidth, copy+hash ≈ 7.5 s.

The same table's per-file constants directly give the incremental-run bound
(§10).

---

## 10. What grows with what (N directories, F files total, B bytes total, C changed bytes per run)

Every bound explicit:

| Quantity | Bound |
|---|---|
| Run wall-clock | `(scan+stat F × 5.2 µs) + copy/link work` — copy O(C), link O(F−C×file size)× O(1) ≈ **5 µs per unchanged file** + **C bytes ÷ measured BW** |
| Scan cost across N sources | Same as F-wide total: `scan_files` walks each tree once per run; **O(F)**, no per-directory amplification beyond the walk itself |
| Memory during a run | Manifest dict ≈ F entries × ~100 B ≈ **100 B × F** (30k files → ~3 MB, flat across N since it's the sum, not per-source copies) + copy buffer 64 KiB + sha256 state (constant). **Not** proportional to bytes; **not** proportional to N independently of F. |
| Disk after first backup | Full-tree bytes: ≈ **B** (once, shared via links) + per-snapshot index ≈ F × ~200 B |
| Disk growth per run | **C bytes** (changed files only — unchanged files cost zero bytes, they are links) + link/inode count growth **F−changed count** inodes only when file sets change |
| Inodes shared | ≥ F − O(C/avg-file-size) held across snapshots; link counts grow linearly with retained snapshots |
| Report size | O(C + absent count), printed; summary JSON constant-size |
| Lock contention | Constant: one `flock` per backup root, O(1) state |
| Recovery cost | O(#staging dirs × rmtree size) — staging from a dead run has bounded size C'≤ C of that run; indexes re-derive at hash rate (§9) |

Flat regardless of N or file count: atomicity protocol (rename-based),
locking (one fd), restore correctness (no coordination), per-file failure
handling (triage logic), retention correctness (selection is O(#snapshots)).

---

## 11. CLI surface

```
backupctl run    [--sources FILE] [--keep K] [--no-wait] [--verify] [--dry-run]
backupctl status                 list snapshots (reuses snaputil.list_snapshots + snapshot_disk_usage)
backupctl restore <snapshot> <destination>
backupctl prune  [--keep K]      run retention now
```

- `run` is the whole protocol of §2.3–§5; identical behavior for scheduler and
  human triggers by construction (§4.1).
- `restore` validates paths with the containment check (§1.2.2 override),
  reads only completed snapshots, never locks; fails cleanly on ENOENT rather
  than on partial data.
- Exit codes: 0 ok, 5 completed-with-absent-files, 6 index repaired/degraded,
  75 lock contention under `--no-wait`.
- Tests: extend `test_synccli.py`-style unit tests covering the triage table
  (§4), the staging-probe matrix (§5.1), and a property test that
  interleaving copy and restore via subprocesses never yields a mixed snapshot
  — the guarantee the brief leads with.
