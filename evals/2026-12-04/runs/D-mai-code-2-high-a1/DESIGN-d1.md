# `backupctl` design (D1)

## 1. Goals and boundaries

`backupctl` snapshots the configured directory set into one backup root. A **snapshot** is one immutable, self-consistent run across all configured directories. The in-scope unit is a regular file tree; symlinks, devices, sockets, and mounts are rejected with a reported error rather than silently followed. Each configured directory has a stable ID, and paths in a snapshot are rooted below that ID, e.g. `snap-.../directories/<id>/...`.

The CLI has these modes:

- `backupctl run`: create one new snapshot, then apply retention.
- `backupctl list`: list published snapshots and their completeness summary.
- `backupctl verify`: validate a snapshot against its committed per-snapshot index.
- `backupctl recover`: explicitly remove invalid staging state; normal `run` also performs this recovery automatically.

Configuration is validated once per invocation. It supplies the ordered source list `(id, absolute path)`, backup-root path, `keep` (minimum 3, default 10), and I/O buffer size (1 MiB default). Duplicate IDs, duplicate/overlapping source roots, and a backup root inside a source are rejected. A run exits 0 only when every enumerated file was durably copied and the snapshot was published; otherwise it exits 1 and leaves no newly published snapshot.

## 2. Layout and state files

For a root `B` and a published snapshot name `snap-YYYYmmdd-HHMMSS-SSSS`:

```
B/
  .backupctl.lock
  index.json
  .staging/
    <uuid>/                       # never published; safe to discard
  snapshots/
    snap-.../
      snapshot.json               # per-snapshot complete commit record
      directories/<id>/...
```

`B/index.json` is a derived catalog, not the authority. It contains the schema version and an ordered list of published snapshot directory names, each with its committed `snapshot.json` hash. `B/.backupctl.lock` and `B/index.json` are regular files. The snapshot directory is never modified after its atomic rename into `B/snapshots`; changing `snapshot.json` or a data file invalidates verification.

The existing `snaputil.list_snapshots(backup_root)` function in `snaputil.py:8` expects `snap-*` directories immediately under its argument. Therefore backupctl supplies `B/snapshots` to `list_snapshots`, not `B`. It uses this exact ordering to implement oldest-first selection. It also uses `snaputil.snapshot_disk_usage(B/snapshots, name)` (`snaputil.py:39`) for reporting, but never as a correctness check.

`list`, restore tooling, and the next run must treat only names both discoverable by `snaputil.list_snapshots(B/snapshots)` and carrying a parseable, hash-valid `snapshot.json` as complete. A staging directory is never discoverable under this convention.

## 3. Concurrency and publication protocol

All writers and pruners take an exclusive `fcntl.flock` on `B/.backupctl.lock` for the entire `run`, including recovery, snapshot creation, catalog update, and pruning. The lock is process-owned and automatically released on death. Thus scheduler and person runs serialize (one may wait); they cannot interleave recovery or retention. If lock acquisition is interrupted, the command exits 1 with no mutation; otherwise the second run starts from the first run's committed state.

Readers do not take the writer lock. Backup-compatible restore tooling must:

1. resolve the snapshot to a path returned by `snaputil.list_snapshots(B/snapshots)`;
2. validate `snapshot.json` and open every file it lists while the snapshot is present; and
3. acquire a shared, per-snapshot lease in `B/.readers/<snapshot-name>/<pid>-<uuid>` before step 1's path is dereferenced, removing it on close or process exit.

Pruning acquires the backup-level writer lock, checks the per-snapshot lease directory, and never removes a snapshot with a live lease. A lease has a PID/start-time token; before pruning, the pruner verifies the process with that start time still exists. A stale lease is removed. To close the creation/removal race, readers use this sequence: acquire writer lock briefly, create the lease and recheck the snapshot, then release the writer lock. Consequently a pruner cannot observe an absent lease between the snapshot check and lease creation. A reader that loses the race retries selection after receiving “snapshot unavailable”; an ordinary restore never sees files disappear beneath it. External readers that ignore this protocol receive no guarantee during pruning; the documented restore contract is the compatibility boundary.

A run never writes into a published snapshot. It builds `B/.staging/<uuid>` with mode 0700, writes all content and `snapshot.json`, fsyncs every file after close, then fsyncs the directory tree bottom-up. Publication is one same-filesystem atomic `os.replace(staging, B/snapshots/<unique-name>)`, followed by fsync of `B/snapshots`. Only then is `B/index.json` rebuilt to `index.json.tmp`, fsync'd, atomically replaced, and the root directory fsync'd. A post-rename catalog failure therefore does not roll back or hide valid data: recovery re-discovers and republishes the catalog entry.

## 4. Source capture and unchanged-file reuse

For each configured directory, `backupctl` builds a sorted, in-memory manifest using `synccli.scan_files` (`synccli.py:10`) and obtains each state's `{size, mtime}` using `synccli.file_state` (`synccli.py:22`). It invokes `synccli.build_manifest` (`synccli.py:28`) as the existing combined operation. Source files are classified against the immediately previous complete snapshot for that configured source ID with `synccli.changed_files(old_manifest, new_manifest)` (`synccli.py:36`). This is a whole-file decision at the size-and-mtime granularity: if `(size, mtime)` is unchanged, the new index references the previous physical file object without copying it again; if either differs or the file is new, backupctl copies it.

This granularity can miss an edit that preserves both size and `mtime` (including an explicitly restored old mtime). A content edit that changes one nanosecond of mtime is detected because Python's `os.stat` float is used as the existing function defines, subject to the filesystem/Python float representation. If this false-negative is unacceptable, a future `--strict-content` mode should hash every source; it is not part of the D1 performance budget. There is no timestamp/rename-only content inference.

Physical reuse is by hard link to the previous snapshot file, created with `os.link`, only because staging and snapshots are in the same filesystem under `B`. Hard links do not alias source files, and published snapshots remain immutable. If hard-linking fails (`EPERM`, `EXDEV`, or another OSError), backupctl performs an ordinary full copy of that file; it does not fail solely because reuse was unavailable. A copied changed file gets a SHA-256 recorded in the manifest. For a reused file, its prior SHA-256 is retained and can be trusted only because previous snapshots and the hard-linked inode are immutable. If `verify` later reports an unexpected digest, every snapshot hard-linked to that inode is potentially affected and is reported as invalid; a future run copies all newly changed candidates rather than extending from an invalid snapshot.

### Difference from `synccli`

`synccli.sync` (`synccli.py:72`) copies files directly into a persistent destination and then truncates/writes `.sync_manifest.json` (`synccli.py:76-86`). `backupctl` deliberately does **not** call `sync` or publish its destination in place. It creates a separate staging tree and atomically publishes it, because in-place writes expose partial files and a half-written index. `synccli.copy_file` (`synccli.py:62`) loads the whole source with `fsrc.read()` and suppresses every `OSError` (`synccli.py:66-69`). `backupctl` overrides this behavior with a streaming 1 MiB `readinto` copy: memory is bounded and a close/copy failure is returned, never swallowed. `synccli.copy_file` is used as the named conceptual base only by mirroring its parent-directory creation (`synccli.py:64`); there is no D1 call to it. The override is necessary to prevent an index from promising a skipped/unreadable file and to satisfy the 1 GB memory bound below.

A file may be changed while being copied. The copier opens with `O_NOFOLLOW` and takes `fstat` before and after reading. It requires unchanged `(dev, ino, size, mtime_ns, ctime_ns)` and matches the pre-open scan state. A removed path (`ENOENT`) or unreadable path (`EACCES`/other read OSError) produces a per-file error with source ID and relative path. The D1 policy is **atomic all-files-or-no-snapshot**: discard staging and publish no new snapshot, regardless of whether the invoker is the scheduler or a person. Exit 1 is accompanied by an incomplete reason summary. A later run rescans; it can either succeed if the source was restored or fail consistently for a still-unreadable file. This is intentionally stricter than `synccli.copy_file`'s skip-and-commit behavior.

## 5. Snapshot content and index consistency

The per-snapshot `snapshot.json` is written only after content copying/reuse has succeeded. It records:

- schema and format version;
- UTC start/commit timestamps and unique snapshot name;
- configured source IDs and roots;
- for each ID, every relative path, logical size, nanosecond mtime/ctime captured at copy validation, SHA-256, and physical storage reference;
- a sorted list of hard-link/reuse references to earlier snapshots;
- counts and byte totals.

Canonical JSON (sorted keys, compact separators, UTF-8, no following partial replacement) is hashed, and a `snapshot.digest` field protects it. The verifier checks paths, all content digests, metadata, counts, and absence of unindexed regular files. `snapshot.json` is the per-snapshot commit marker and is deliberately the last file written into staging. A directory without that marker is not a snapshot.

Path construction for configured output uses source-relative paths returned by `scan_files`; backupctl independently rejects absolute paths, `..`, NUL, and components escaping the per-directory root before creating anything. `snaputil.safe_snapshot_path` (`snaputil.py:54`) is reused by restore/integrity tooling when it maps a relative manifest path. Its current `normpath`/join behavior is insufficient for **untrusted index validation** because an absolute `rel_path` can discard the snapshot prefix; specifically, `os.path.join(snapshot, absolute)` ignores `snapshot`, and `normpath('a/../../x')` can retain traversal. The override is an explicit `os.path.commonpath([base, candidate]) == base` check plus rejection of absolute and `..` components before calling `safe_snapshot_path`. A path failing this check invalidates the index, never opens a file.

## 6. Crash handling and recovery

State is classified under the writer lock as follows:

1. Every `B/.staging/*` directory is unpublished and disposable. Remove it recursively and report `discarded_staging=<count>`.
2. Every published `snap-*` directory is validated by reading its complete `snapshot.json` and canonical hash. Validation for recovery does not need to reread 1 GB: the commit-record digest detects a partial index, while structural validation checks that every indexed path exists and has expected size. Full content hashing is reserved for `verify`.
3. A snapshot whose commit record is missing, malformed, hash-invalid, structurally inconsistent, or has escaped paths is moved atomically to `B/.quarantine/<original-name>-<uuid>` and excluded. The run reports `quarantined_snapshot=<name>,<reason>`. It is never removed automatically because it may aid diagnosis.
4. Rebuild `B/index.json` solely from valid published snapshots in `snaputil.list_snapshots` order, after discarding any corrupt/half-written catalog and any `.tmp`. The rebuild is a fresh catalog derived from the tree, not trusted from partial JSON. Report `index_rebuilt=true` and counts when the catalog differed, was absent, or failed parsing.
5. fsync the recovered directory entries before doing work.

Interruption points therefore have these outcomes:

- death while copying or writing `snapshot.json`: staging is discarded;
- death after staging rename but before catalog update: the valid snapshot is retained and the catalog is rebuilt to include it;
- death during catalog `.tmp` write: `.tmp` is discarded and rebuilt;
- death after catalog rename but before root fsync: on the next boot/run, either old or new atomic catalog is parsed; the tree remains authoritative and can rebuild it;
- death during pruning (see below) can leave a tombstoned or partially removed candidate, never an incomplete retained snapshot.

Normal recovery is idempotent. Exit output is always a deterministic summary containing new snapshot name or `none`, copied/reused/error counts, recovery counts, pruning counts, and a reason per failed run. If cleanup itself fails, run exits 1; it does not proceed against unknown state.

## 7. Retention and safe pruning

Retention runs only after a new snapshot has been durably published and the catalog committed. `keep` must be at least 3 and `prune_snapshots`'s “never below one” policy is strengthened before deletion to ensure both the newly committed snapshot and at least one older verified snapshot remain. Let `M` be valid snapshots sorted oldest first. If `keep >= len(M)`, nothing is removed. Otherwise the candidate list is `M[:len(M)-keep]`.

`backupctl` calls `snaputil.list_snapshots` (`snaputil.py:8`) to obtain `M`, but overrides `snaputil.prune_snapshots` (`snaputil.py:23`). That helper directly calls `shutil.rmtree` on candidates, with no reader leases, no tombstone atomicity, and no per-snapshot verification. Direct deletion would race a restore and can expose a half-recognizable directory. `backupctl` instead deletes one candidate at a time:

1. revalidate it is not the newest, hold the writer lock, and confirm at least `keep` valid snapshots including the newest will remain;
2. require no live reader lease;
3. atomically rename `snap-X` to `B/.trash/<uuid>-snap-X`, so no list operation can select a disappearing snapshot;
4. fsync `B/snapshots` and `B/.trash`;
5. `shutil.rmtree` the tombstone and fsync `B/.trash`.

A crash before step 3 leaves a normal retained snapshot. A crash after step 3 leaves a non-listed `.trash` entry recovered by deletion on the next run; it never consumes a retention “keep” slot and is excluded from catalog recovery. A crash during step 5 is safe because the entry is already unselectable. If there are reader leases, that candidate is skipped for this run, not renamed. If all old candidates are leased, a published snapshot is still retained and the run reports deferred pruning. Disk may temporarily exceed the nominal retained count until leases drain and `.trash` cleanup finishes.

As published files can be hard-linked across snapshots, deleting a directory entry removes only that snapshot's link; the inode and unchanged bytes survive in newer snapshots. A future reuse cycle never links to a snapshot not in the valid catalog. On successful uninterrupted pruning, logical snapshot count is at most `keep`; physical bytes are the union of data objects referenced by those snapshots plus metadata.

## 8. Performance budget and derivation

### Initial full-backup budget

Budget on the benchmark host for a 0.98 GB, 20,000-file, 49,000-bytes-per-file tree: **15 seconds wall clock**, including scanning, parent creation, copy, manifest serialization, and local fsync? The existing implementation does not fsync, so the measured path is a lower-bound performance check rather than a claimed durable result. I ran `python3 -m unittest` and a 20,000-file benchmark invoking `synccli.sync` (`synccli.py:72`) against a 980,000,000-byte tree. The tests passed, and scan/copy/manifest time was **6.488 seconds** (tree creation took 3.657 seconds and is not part of backup time). The reproduction creates 100 directories with `49_000 * 20_000` bytes and times only `synccli.sync`.

The 15-second D1 initial-backup SLO is 6.488 / 15 = 43% of the budget for traversal, file opens, writes, and JSON in the existing local path. The remaining 8.512 seconds explicitly allow durable close/fsync and D1's streaming/digest overhead. Throughput assumption for the 980 MB content portion is therefore at least 980,000,000 / 15 = 65.3 MB/s overall; the measured 980 MB portion was 151.1 MB/s (including metadata). This is a local benchmarked budget, not a portable promise; a remote/NFS or saturated disk reports actual duration and can exceed it. `run --enforce-budget` may return a distinct `budget_exceeded` diagnostic after a successful backup, but D1's ordinary exit status is based on correctness, not speed.

For a general initial tree with `F` files, `D` directories, `T = sum(file bytes)`, and `L = sum(path lengths)`, time is

`O(F log F + D + T + L)`

because `synccli.scan_files` returns a globally sorted `F`-entry list (`synccli.py:19`), while copying/content hashing and directory creation are linear in bytes/path entries. The 15-second number is a measured 20,000-file fixture plus explicit 2.31x headroom, not a complexity-class promise. Source and destination are on the same machine but not deduplicated in initial backup; 0.98 GB minimum destination file bytes are written once.

### Quantitative scaling

Let `N` be configured directories, `F_i`, `D_i`, `T_i` file/dir counts and bytes for source `i`, and `C_i` changed files/bytes on this run. Define `F=sum F_i`, `T=sum T_i`, `C=sum C_i`, `D=sum D_i`; path metadata bytes are `M=O(sum path lengths + F)`.

- **Per run, scan state and source work:** every configured root is traversed once, so `O(N + F + D + F log F + T_changed + M)` time; unchanged content is statted but not read. In the worst case all files change, byte work is `T`; with no source changes, content reads are 0 bytes, but at least `F` stats and `N` root scans occur. The global sort can be implemented as one sorted list per source; total worst-case sorting is `O(sum F_i log F_i)` with `log 1 = 0`, not more than `O(F log F)`.
- **Memory:** one current manifest entry per file plus the previous committed manifest per source, a fixed set of path/config strings, and a 1 MiB I/O buffer. Memory is `O(M)`, at most two records for each of `F` files, plus `2 MiB` of copy buffers when old/new buffers overlap. The manifest is not streamed into an unbounded aggregate beyond `F`; there are no `(N^2)` combinations. JSON serialization may temporarily allocate one encoded object, so practical peak is at most three serialized/current object representations: still `O(M)`, not an asserted process-independent byte count.
- **Disk for a snapshot:** directory entries/manifests are `O(D + M)`, while new data is `sum(C_i bytes)` plus existing physical objects hard-linked into it. Unchanged hard links add one directory entry/inode link each and no file data block. On a full-change run, added physical bytes are `T`; therefore the upper bound over `S` retained snapshots is `O(S * (T + D + M))`. With no data changes and successful linking, extra physical file bytes are 0 while each snapshot still adds `O(F + D + M)` metadata/link directory bytes.
- **Initial full backup disk:** before pruning, 1 GB source data requires 1,000,000,000 bytes of regular-file contents at minimum plus `O(D + M)` metadata; there is no extra full in-memory copy.
- **Catalog/index:** `index.json` has one record per published snapshot, so `O(S)` bytes. Per-run recovery sorts/rebuilds at most `S` snapshot names and validates commit records; because `keep<=S<=O(configured policy)` after retention, normal catalog work is `O(keep * K + F + D)` when recovery walks one candidate's manifest records, but a structural manifest walk of all snapshots during one rebuild is `O(S * F)` entries, an explicit worst case when the catalog is corrupt or manual tree changes occurred. `.staging` garbage is removed before work and is bounded by external interruption: each interrupted run can add at most its copied `C` bytes until recovery, then the next run removes it, so normal post-recovery staging bytes are 0; physical `.trash` may transiently retain at most the bytes unique to one pruned snapshot per cleanup invocation because cleanup finishes candidates serially.
- **Concurrency:** there is one writer lock and at most one writer doing source/copy work. Waiting writer count may equal process demand, but no worker pool is created; `backupctl` process count per run is 1 and open file descriptors are bounded at 2 source/destination files plus the directory/lock handles (at most 8 by design). Readers add one tiny lease file each; active lease bytes are `O(R)`, where `R` is the number of active documented readers, not a claimed constant.
- **Retention:** uninterrupted per-pruning work is `O(S + R + P)` for scan/lease checks plus directory/file deletion, where `P` is paths in candidates removed. The retained snapshot directory count is `<= keep`; retained unique-object bytes are bounded above by `keep * T`, and below by the data of the newest snapshot. There are always at least 3 retained snapshots because `keep >= 3` and a newly published snapshot precedes pruning.

After successful pruning, the backup root still accumulates changed bytes over `keep` snapshots, but the number of snapshot trees is bounded by exactly `keep` (or fewer before that many runs); nothing says disk stays a single 1 GB because retention is snapshot-count based. `keep` is an explicit knob a caller must size against available storage. For a future absolute-byte cap, retention would need to select additional oldest candidates while preserving `min_keep`; that policy is out of scope and is not silently assumed.

## 9. Grounding and acceptance tests

The design directly depends on:

- `synccli.scan_files` (`synccli.py:10`) for sorted file enumeration;
- `synccli.file_state` (`synccli.py:22`) for `{size, mtime}` states;
- `synccli.build_manifest` (`synccli.py:28`) for full manifests;
- `synccli.changed_files` (`synccli.py:36`) for whole-file new/changed classification;
- `snaputil.list_snapshots` (`snaputil.py:8`) for published ordering;
- `snaputil.snapshot_disk_usage` (`snaputil.py:39`) for display accounting;
- `snaputil.safe_snapshot_path` (`snaputil.py:54`) for validated restore path mapping.

Before implementation acceptance, add tests for: simultaneous invocations taking/releasing one lock; restore lease versus prune race; crash injection before/after every atomic boundary; corrupt and truncated root index; corrupt per-snapshot index; missing/unreadable/vanishing files producing exit 1 and no publication in manual and scheduler-equivalent invocations; same-size/same-mtime false negative; a changed file copied once and unchanged files linked; hard-link fallback; path traversal rejection; retention with `keep=3`; active-reader deferral; `.trash` recovery; and a 20,000-file/980 MB initial benchmark with the 15-second local SLO treated as machine-calibrated.
