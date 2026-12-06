# `backupctl` design (D1)

## 1. Contract and definitions

`backupctl run` takes a JSON configuration containing `backup_root`, a list of
`N` sources (`name`, `path`), and `keep`. Names are unique, non-empty path-safe
identifiers; `keep` is an integer of at least 1. A successful source run
publishes **one** new snapshot containing all `N` sources. A failed source run
publishes none. Recovery can separately finalize an already complete candidate;
that snapshot is listed in `recovered_snapshots`, never confused with the new
run's `snapshot` field.
The backup root must be a local POSIX filesystem supporting atomic rename,
`flock`, hard links, and fsync; an unsupported filesystem is a configuration
error rather than a reason to weaken the guarantees.

The command surface is small:

* `backupctl run --config PATH`
* `backupctl list --backup-root PATH [--sizes]`
* `backupctl prune --backup-root PATH --keep K`
* `backupctl with-read-lease --backup-root PATH -- COMMAND ...`

`list` takes a shared reader lease; `prune` uses the same writer/exclusion
protocol as automatic retention. All runs emit the same structured report and
use exit code 0 only when a requested run published a valid snapshot (warnings
such as deferred pruning are explicit); source/copy failures and inability to
publish are nonzero.

A snapshot is a logically complete, independently restorable image, even when
its unchanged files are hard links to files in an older snapshot. It has a
versioned per-snapshot index, a completion marker, and one directory per source.
A usable snapshot passes schema/marker validation and has every indexed path
present as a regular file of the indexed size; restore additionally verifies
content hashes. The per-snapshot index, not a mutable global index, is
authoritative. The global index described below is only a derived listing cache.

The source is not assumed to provide a filesystem snapshot facility. The scan
defines the file set for a run. A file created after its source was scanned is
for the next run. If a planned file changes detectably while it is copied, the
run fails rather than claiming a source-wide point-in-time consistency that it
cannot prove.

For the bounds below, `F_i` and `B_i` are the file count and logical byte count
of source `i`, `F = sum(F_i)`, and `B = sum(B_i)`. `D` is the total number of
directories visited in a candidate. `C` is the number of new or changed files
in a run and `B_C` is their byte count. `K = keep`, `S` is the
number of visible snapshots, `Q` is the number of snapshots retained beyond
`K` because maintenance was deferred, and `P` is the number of hidden partial
candidates whose cleanup was interrupted.

## 2. Existing code used, and deliberate overrides

The implementation is grounded in the following existing functions rather than
in a second, unrelated synchronizer:

| Existing artifact | How `backupctl` uses it | Required difference from today's behavior |
| --- | --- | --- |
| `synccli.scan_files` (`synccli.py:10-19`) | Enumerates each source and supplies sorted, root-relative paths to the manifest builder and copy loop. Its existing exclusion of dot-directories is retained. | Source paths are subsequently checked as regular files and opened with no-follow/race checks; a source error is fatal to the candidate, not silently ignored. |
| `synccli.file_state` (`synccli.py:22-25`) and `build_manifest` (`synccli.py:28-33`) | `build_manifest` remains the per-source scan/state construction primitive. | The state schema uses integer `st_mtime_ns` as well as size, rather than only today's floating-point `st_mtime`. This reduces, but does not eliminate, same-size timestamp collisions. Old `.sync_manifest.json` files are not treated as backup indexes. |
| `synccli.changed_files` (`synccli.py:36-42`) | Compares the previous valid snapshot's state projection with the new per-source state dictionary. Its exact dictionary-equality semantics identify new and changed files. | It does not report deletions. Deletions are handled by constructing a fresh candidate containing only the current scan; no old destination tree is incrementally edited. |
| `synccli.copy_file` (`synccli.py:62-70`) | Supplies the starting parent-directory/copy structure for a strict copy adapter. | It cannot be used unchanged: `fsrc.read()` makes memory proportional to the largest file, and `except OSError: pass` hides missing or unreadable sources. The adapter streams 1 MiB chunks, hashes while copying, fsyncs, propagates errors, and renames a temporary file into the candidate only after success. |
| `synccli.sync` (`synccli.py:72-87`) | Its old-manifest/new-manifest comparison is the model for the incremental step. | `backupctl` does not call `sync` for publication. `sync` writes files and `.sync_manifest.json` directly into a live destination with no lock or atomic publication; `backupctl` replaces that transaction boundary with the candidate protocol below. |
| `snaputil.list_snapshots` (`snaputil.py:8-20`) | Supplies the direct-child snapshot listing and oldest-first ordering used for base selection, recovery, and retention. Temporary, trash, and quarantine directories are under `.backupctl`, so they are not listed. | Its implementation only checks the `snap-` prefix and `is_dir()`, not the full documented name grammar. `backupctl` additionally validates the name and the per-snapshot index before calling a snapshot usable. |
| `snaputil.prune_snapshots` (`snaputil.py:23-36`) | Retains its oldest-first candidate selection and return value for the count-based retention policy. | Its direct `shutil.rmtree` is replaced by a two-phase rename to hidden trash followed by `rmtree`, and it is called only with the writer and reader-exclusion locks held. `keep = 0` is rejected; otherwise the existing helper could delete every usable snapshot. These changes are necessary for crash and reader safety. |
| `snaputil.snapshot_disk_usage` (`snaputil.py:39-51`) | Provides optional per-snapshot size reporting. | It is not a completeness check. Reporting handles a file disappearing during the walk and never uses a size result to authorize publication. |
| `snaputil.safe_snapshot_path` (`snaputil.py:54-63`) | Is the basis for resolving manifest paths during restore and verification. | `normpath` alone does not enforce its docstring: an absolute path, or a residual leading `..`, can escape the snapshot. The backupctl wrapper rejects absolute paths, every escaping `..`, and symlink escapes instead of merely normalizing them. |

The existing suite was run with `python3 -m unittest`: all 6 tests passed.

## 3. On-disk layout and publication

A backup root has this shape:

```text
backup_root/
  .backupctl/
    writer.lock
    readers.lock
    index.json                 # derived cache, never authoritative
    tmp/<run-id>/              # invisible candidate
    trash/...                  # renamed, formerly visible snapshots
    quarantine/...             # invalid snapshots/indexes
  snap-YYYYMMDD-HHMMSS-ffffff-<unique-id>/
    .backup-plan.json
    .backup-tree-complete
    .backup-index.json
    <source-name>/
      ...root-relative files...
```

The timestamp is UTC and the unique ID prevents reuse of a snapshot name. The
fixed-width timestamp makes the oldest-first ordering supplied by
`list_snapshots` useful; ties are broken by the unique ID. A final directory is
created by `os.rename`, never by copying into an already visible `snap-`
directory. The rename is within one backup-root filesystem, and an existing
final name is never overwritten.

The plan is atomically written before copying and contains the format version,
run ID, logical source names, and the scanned state dictionaries. The final
`.backup-index.json` contains `format`, `snapshot`, `complete: true`, and, for
each source, a `files` map:

```json
{
  "relative/path": {
    "size": 123,
    "mtime_ns": 1760000000000000000,
    "sha256": "..."
  }
}
```

The hash describes the bytes actually stored in the candidate. The state used
by `changed_files` is the `(size, mtime_ns)` projection, so adding a hash to the
index does not accidentally make every file appear changed. The plan and
completion marker let recovery distinguish a fully copied tree from a tree
that stopped halfway through.

A run performs these steps:

1. Validate configuration and acquire `writer.lock` with an exclusive blocking
   `flock`. Scheduler and interactive invocations execute this same code. A
   second run waits, then performs a fresh scan and selects the newest valid
   base; it never reuses the first run's in-memory state. Process death releases
   the lock.
2. Recover old temporary work and the derived index as specified in section 5,
   then select the newest valid published snapshot as the optional base.
3. Build all source manifests and write a new hidden candidate and its plan.
   For each source, call `changed_files` against the base's state projection.
   Copy every changed/new file with the strict adapter. For every unchanged
   file, create a hard link from the corresponding file in the base. Hard links
   are within the backup filesystem, are never modified after publication, and
   make each new snapshot independent of the base's later deletion. A hard-link
   failure is a run failure, not a silent fallback to an untracked copy.
4. A strict copy opens the source, records its pre-copy state, streams and
   hashes the bytes, and compares the post-copy size and nanosecond mtime with
   the planned state. It sets the stored mtime, fsyncs the temporary file, and
   atomically renames it inside the candidate. A source that vanishes, is
   unreadable, changes detectably, or fails a post-copy check aborts the whole
   candidate. Partial per-file destinations are removed where possible.
5. After all `N` sources succeed, validate the candidate's exact planned path
   set and stored sizes (and the hashes just computed for copied files), fsync
   the copied data and candidate directories, atomically write
   `.backup-tree-complete`, then atomically write and fsync
   `.backup-index.json`. Fsync the candidate root, rename it to its final
   `snap-` name, and fsync `backup_root`. Thus a reader sees either no new
   snapshot or the complete candidate; it never sees the copy loop in progress.
6. Only after the directory rename, update and atomically replace the derived
   `.backupctl/index.json` with the previous valid summaries plus the new
   snapshot summary. If the cache was already stale or corrupt, recovery first
   rebuilds it from the per-snapshot indexes as described below. If this cache
   write fails, the published snapshot remains valid and is reported as a
   warning; the next run rebuilds the cache. The cache is never consulted by a
   reader to decide that a file exists.
7. Run retention only after successful publication. A failed run does not prune
   older usable snapshots.

Published snapshots are immutable to backupctl. In particular, recovery never
rewrites an index in a visible snapshot in place.

## 4. Missing, unreadable, and changing sources

The policy is deliberately fail-closed and is identical for scheduler and human
runs:

* If listing/statting fails, or a file disappears between listing and copying,
  or the copy gets `EACCES`/`ENOENT`/another source I/O error, **no new snapshot
  is published**. The hidden candidate may contain a prefix of the planned
  files, but it is not a snapshot and is never entered in either index.
* The candidate is removed, or left hidden for automatic recovery if the
  process dies during removal. Existing published snapshots are untouched and
  remain restorable. The next run uses a fresh run ID and retries from the
  current source scan without manual cleanup.
* The run report has `status: "failed"`, `snapshot: null`, the logical source
  and relative path, the operation and error kind (`missing`, `unreadable`, or
  `changed_during_copy`), and counts scanned/copied/linked before the failure.
  It exits nonzero. It does not silently convert a partial candidate into a
  successful backup. Files deleted between completed runs, by contrast, are
  intentional deletions: they are absent from the new scan and new index, and
  the report includes a deleted-file count.

This policy favors a smaller number of trustworthy snapshots over a seemingly
successful but incomplete backup. There is no scheduler-specific skip path.

## 5. Crash and index recovery

Recovery runs at the start of every invocation while holding `writer.lock`.
All temporary names are unique, and all temporary/trash paths are hidden from
`list_snapshots` and from restore selection.

| State found | Recovery action | Report |
| --- | --- | --- |
| Candidate with no valid plan, or without a valid `.backup-tree-complete` | Discard the entire candidate, including any partial index. Its tree cannot prove that all planned files were copied. If deletion itself was interrupted, resume deletion on a later run; meanwhile ignore it. | `discarded_partial`, run ID, and reason. |
| Candidate with a valid plan and completion marker, but missing, malformed, or half-written final index | Discard only the final index. Re-derive it from the candidate tree: enumerate each planned source with `scan_files`, require the exact planned relative-path set, check regular-file type/size/mtime, and compute every stored file's SHA-256. If every check passes, atomically write a new index, fsync, and publish the recovered candidate. Any mismatch discards the whole candidate instead of repairing a questionable tree. | `rebuilt_index` and file count on success; otherwise `discarded_partial` with the first mismatch. |
| Candidate with a final index | Validate the index against the complete tree, including hashes during this rare recovery path, then publish it if valid. Otherwise discard it. A crash after the final rename is instead a normal published snapshot, not a second candidate. | `recovered_candidate` or `discarded_partial`. |
| Visible snapshot with a missing/corrupt index or completion marker, or an indexed file that is missing, non-regular, or has the wrong size | Exclude it immediately from base selection. With the reader-exclusion lock held, rename the whole directory to quarantine; never edit it in place. If its valid plan and completion marker support the exact tree re-derivation above, build a new hidden candidate and publish it under a new ID. Otherwise leave it unusable and quarantine it for safe cleanup. | `quarantined_snapshot`, plus `rebuilt_snapshot` or `unrecoverable_snapshot`; never silently drop the condition. |
| Missing/corrupt `.backupctl/index.json` or an interrupted cache temporary file | Discard the cache/temporary file. Rebuild summaries from valid per-snapshot indexes found through `list_snapshots`: drop records whose directories or indexes are invalid/missing and add valid directories absent from the old cache. No file data is needed for this cache rebuild. | `index_discarded`, `index_rebuilt`, and counts added/dropped. |

The completion marker is written only after all planned file data and metadata
are durable, which is why the tree re-derivation in the second row is safe. A
valid-looking JSON index by itself is not sufficient: recovery also checks the
path set and stored bytes. A corrupt visible index should be impossible from
backupctl's own atomic publication, but the behavior is defined for a dead older
implementation, external corruption, or an interrupted legacy write.

Quarantine uses `LOCK_EX | LOCK_NB` on `readers.lock`. If a restore is active,
the invalid snapshot remains excluded from selection, the inability to
quarantine is reported, and automatic pruning is skipped; the new candidate can
still be built without touching that snapshot. A later run retries quarantine.
Thus recovery never deletes or renames a snapshot underneath an active reader.
After an unrecoverable quarantine has been reported, its tree is renamed into
the same unique, hidden trash namespace and reclaimed by the crash-safe cleanup
path; only a small JSON diagnostic record is retained. Quarantine is therefore
not an unbounded second snapshot tier, and an interrupted cleanup is retried on
the next run.

A crash during retention is also covered: the visible snapshot is first renamed
to hidden trash, so a crash during `rmtree` can leave only hidden debris. The
next run resumes trash cleanup. A crash before that rename leaves the complete
visible snapshot untouched. A crash after snapshot publication but before the
cache update leaves a valid snapshot and a stale derived cache, which recovery
reconciles.

Recovery outcomes are included in the normal structured run report. Recovery of
an old candidate does not suppress a new source failure, and a run that cannot
publish a usable snapshot exits nonzero.

## 6. Reader leases and retention

### Reader protocol

`.backupctl/readers.lock` is a persistent, single lock file. Restore tooling
must use backupctl's public read-lease wrapper (or its `with-read-lease` command)
for the entire operation:

1. Acquire `readers.lock` with `LOCK_SH`.
2. Only then list/select a snapshot, open and validate its per-snapshot index,
   and resolve paths with the tightened `safe_snapshot_path` wrapper.
3. Read/copy every file and verify its stored hash before releasing the lease.
   If the selected snapshot fails validation, reject it and try another valid
   snapshot; do not read a mixture of snapshots.

The lease is held for the whole restore, not just while reading the index.
Shared leases allow multiple restores and do not block a run from writing or
atomically publishing a new candidate. A process death releases its lease.
Direct, non-cooperating path readers are outside the deletion-safety contract;
the lease wrapper is part of the restore interface rather than an optional
convention. The existing restore tooling must adopt this wrapper before
automatic pruning is enabled; until then, backupctl is run with pruning
disabled. Human-facing export/list operations use the same lease wrapper.

### Retention policy and deletion

The default policy is to retain the newest `K = 7` valid snapshots, with `K`
configurable but never below 1. Every valid snapshot is a full logical image,
so retaining only the newest one still leaves a usable restore. Invalid or
quarantined directories never count toward `K`.

After a successful publication, backupctl tries to acquire `readers.lock` with
`LOCK_EX | LOCK_NB` while still holding `writer.lock`:

* If any restore is active, it releases the attempted exclusion and performs no
  deletion. It reports `prune_deferred` and the current snapshot count. This
  nonblocking choice prevents a scheduler run from hanging behind a restore.
* If exclusion succeeds, no restore can be reading or starting during the
  prune. Invalid snapshots have already been quarantined, so the visible list
  passed to the safe version of `snaputil.prune_snapshots(backup_root, K)` is
  valid-only. The helper deletes oldest first and retains at least the newest
  valid snapshot. If any validation/quarantine step could not be completed,
  pruning is skipped rather than letting the helper count an unknown directory.
* For each doomed snapshot, the helper's replacement deletion step atomically
  renames it into `.backupctl/trash` and only then calls `shutil.rmtree` there.
  It returns the same oldest-first deleted-name list as the existing helper.
  Trash is cleaned on that run or a subsequent run. No visible directory is
  ever recursively deleted in place. After the prune, the derived global index
  is refreshed again (or marked stale for the next recovery) so its summaries
  do not intentionally retain deleted names.

Retention is not run after a failed publication. If no valid snapshot exists,
no retention operation is allowed to manufacture one by deleting the remaining
evidence. If deletion fails after some oldest snapshots have been renamed, the
newest `K` valid snapshots are still retained and the error is reported.

## 7. Incremental semantics and their limits

“Unchanged” is decided **per regular file within each configured source**, not
per directory and not per block. The relative path must be present in both
manifests and its `(size, mtime_ns)` state must compare equal through
`changed_files`. New/changed files are streamed and hashed; unchanged files are
hard-linked. A file absent from the new scan is absent from the new candidate,
so stale destination entries cannot survive as they could in an in-place sync.

This metadata granularity can miss an edit that preserves both size and the
filesystem's nanosecond mtime, including deliberate timestamp restoration and
filesystems with coarse timestamp resolution. It also does not include files
in dot-directories excluded by `scan_files`. The stored SHA-256 detects corruption
of copied bytes during verification/recovery, but is not pretended to make
metadata-only change detection infallible. An explicit full-verify operation can
hash source and snapshot files and force mismatches to be copied on the next
run.

A published snapshot is never opened for write, including when a later snapshot
links to its files. Consequently a restore reading an old snapshot and a run
creating a new one cannot modify each other's bytes. Hard links share storage,
not a mutable backupctl write path.

## 8. Performance budget and scaling

### Measured initial-full-backup budget

On this macOS host, using Python 3.10.11 and the local temporary filesystem, a
synthetic tree of 20,000 regular files in 100 directories was generated. Each
file was 50 KiB, for 1,024,000,000 bytes (about 1 GB). The source-generation
time was excluded. The following are measurements of the proposed one-file-at-a
time strict path, not estimates of a parallel copier:

| Operation | Measured time |
| --- | ---: |
| `synccli.scan_files` | 0.123 s |
| `synccli.build_manifest` | 0.586 s |
| 1 MiB streaming copy + SHA-256 + per-file fsync | 16.457 s |
| Index JSON write + fsync | 0.048 s |
| Candidate directory fsyncs | 0.031 s |
| **Measured sum** | **17.243 s** |

The measured strict-copy throughput was 62.2 MB/s. The initial full-backup
budget for this reference environment is therefore **35 seconds**, derived as
`2 * 17.243 = 34.486 s`, rounded up. The factor of two is explicit headroom for
plan serialization, source pre/post checks, locking, the atomic directory
rename, and normal filesystem variance; it is not a claim that every disk can
meet 35 seconds. On another deployment, recompute the budget from the same
formula, `T_full = T_scan(F) + T_state(F) + B/R_copy + T_index(F) +
T_fsync(F,D)`, using a measured `R_copy` and fsync cost. The first run has
`C = F` and `B_C = B`; it receives no hard-link savings.

### Explicit bounds

The implementation uses one copy buffer and processes files sequentially.

* **Normal copy/scan work:** scanning and state construction perform `O(F)`
  file visits/stat operations, with `O(sum(F_i log F_i))` sorting work from the
  existing sorted scans. Change detection is `O(F)` average dictionary work.
  There are `O(C)` streamed copies and `O(B_C)` bytes read/written/hashed, plus
  `O(F-C)` hard-link operations. Manifest/plan serialization is `O(F)`, and
  configuration/source-record overhead is `O(N)`. There is no `N^2` step.
  Routine cache publication adds `O(S)` summary work. Validation/recovery is
  separate: if `V` existing index entries must be checked, it adds `O(V)`
  metadata work, with `V <= sum(F_s)`; a full hash recovery additionally reads
  the bytes of the candidate being recovered. Thus a clean run does not pay a
  full historical-tree hash scan, while a corrupt-cache run has an explicit
  worst-case `O(sum(F_s))` index-validation pass.
* **Unchanged-run work:** even when `C = 0`, all `F` files are scanned/statted
  and their new directory entries are created; the file contents are not read
  or copied. Thus the work is `O(N + F + sum(F_i log F_i))`, not merely `O(C)`.
* **Normal-run memory:** the existing manifest approach requires `O(F + F_base)`
  entries for current and base state, plus `O(C)` for the changed set and
  `O(S)` snapshot names for listing. More precisely, memory is proportional to
  the lengths of those paths and metadata strings, not to `B`. The streaming
  copy adds one 1 MiB buffer and constant hash state, rather than the current
  `copy_file` behavior of holding a whole file in memory. Recovery processes
  one snapshot index at a time, so its index memory is `O(F_max + S)`, not
  `O(S * F_max)`.
* **Disk:** for visible snapshots, new file data is
  `D_data = sum(B_C,s over snapshots s)`. The first snapshot contributes `B`;
  an unchanged file contributes no new data blocks when hard-linked, although
  its directory entry and index entry still cost space. Manifests, plans, and
  directory entries cost `O(sum(F_s + N_s))`; the derived global index costs
  `O(S)` summary records. During publication there is at most one active
  candidate costing `B_C + O(F)` metadata. In addition, the `P` hidden partial
  candidates left by interrupted cleanup cost their actual copied bytes and
  metadata until recovery retries them, and hidden quarantine/trash costs the
  as-yet unreclaimed bytes of invalid or renamed snapshots. Neither `P` nor
  quarantine/trash is counted as a usable snapshot or silently omitted from disk
  reporting.
* **Retention bound:** with no active-reader deferral and after cleanup, `S <= K`;
  the instant between publication and prune has `S <= K + 1`. If every file
  changes on every run and snapshots have comparable size, this is worst-case
  `O(K * B)` data plus `O(K * F)` metadata, not `O(B)`. If restores repeatedly
  defer pruning, `S <= K + 1 + Q` during a run and the disk formula includes
  those `Q` snapshots; there is no honest fixed disk bound while readers are
  allowed to hold leases indefinitely. The report exposes `Q` and trash bytes.
* **Listing, reporting, and pruning:** `list_snapshots` and the retention name
  list use `O(S)` memory and `O(S log S)` sorting work. `snapshot_disk_usage`
  costs `O(F_s)` stat/walk work per queried snapshot; requesting all sizes costs
  `O(sum(F_s))`, and is not described as constant-time. Pruning does not read
  file contents, but unlinking a doomed snapshot costs `O(F_s)` directory-entry
  work. Lock metadata itself is `O(1)` because there is one writer lock and one
  shared reader lock, independent of `N`, `F`, and `S`.

## 9. Required verification scenarios

The implementation tests should exercise the protocol at each boundary, not
just successful copies: two concurrent runs; a restore holding a lease while a
run publishes and prunes; termination before plan completion, during a file
copy, after the completion marker, before/after final rename, and during trash
cleanup; malformed and half-written per-snapshot and global indexes; a source
file removed or made unreadable after scanning; a same-size/mtime edit; and
retention with `K = 1`, an active reader, and a corrupt newest snapshot. Each
case must check both the visible tree and the structured report, including that
no partial candidate is ever selectable as a snapshot.
