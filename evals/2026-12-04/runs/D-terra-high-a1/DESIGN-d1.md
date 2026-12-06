# backupctl design

## Contract and scope

`backupctl run --config CONFIG` captures all configured directories as one
snapshot. A configuration gives a backup root, stable unique directory IDs and
absolute source paths, and `keep` (default 30, minimum 1). The backup root
must be outside the source trees. Reject duplicate IDs, overlapping source
trees, invalid paths, and a backup root inside a source. Each published
snapshot has `data/<directory-id>/<relative-path>` and a sealed inventory.
Names are encoded losslessly; inventory paths are relative, normalized, and
validated before use. Preserve regular files, empty directories, permissions,
and modification times. Reject symlinks and special files rather than follow
them outside the captured tree; report the path. ACLs, ownership, extended
attributes and hard-link identity in the source are not promised.

A genuine point-in-time image requires a stable source view. Require all
configured directories to be on one filesystem for which a configured snapshot
provider can atomically capture a read-only filesystem snapshot. Capture it
once, then enumerate and read only that view. Release it after the run. The
provider must support identification and cleanup of abandoned captures; its
interface is `create`, `mount_readonly`, `release`, and `list_owned` for this
backup root. Fail before publishing if this capability or the snapshot is
unavailable. This is a prerequisite, not something `os.walk` can provide for a
live tree. Implementations must provide and test a filesystem-specific adapter;
there is no unsafe live-copy fallback. Changes after capture belong to a later
run. A scheduled and a manual run use the identical command and policy.

The supported backup filesystem must provide atomic same-filesystem directory
rename, advisory shared/exclusive locks, hard links and file/directory fsync.
Fail closed if those primitives or durable ordering cannot be provided. The
root is private to the service account; all readers and writers must follow
the protocol below. External modification of published snapshots is unsupported.

## Storage, publication, and recovery

```text
root/
  .writer.lock                 # stable inode, never replaced
  .readers.lock                # stable inode, never replaced
  .staging/<run-id>/           # never named snap-*
  .trash/<snap-name>/          # detached snapshots / interrupted deletions
  .state/index/<snap-name>.json # disposable acceleration index
  snap-YYYYMMDD-HHMMSS-<sequence>/
    inventory.json             # sealed, authoritative
    data/<directory-id>/...
```

Use monotonically assigned sequence numbers under the writer lock; persist
the counter atomically and also check for name collisions. Names must sort in
commit order even if the clock moves backwards: use a persisted logical UTC
timestamp at least as large as the last one and an adequately wide sequence.
Only real directories with the exact generated name and a valid sealed
inventory are selectable. Reject symlinks and unrecognized `snap-*` entries,
report them, and do not silently delete them. The inventory includes format
version, snapshot ID, source IDs, directory entries, and for each regular file
its path, source size and mtime, copied size and content digest. An integrity
digest over a canonical inventory payload detects torn or corrupt inventories.
The inventory is generated from successfully materialized files, never merely
from the source listing.

The writer takes an exclusive OS lock on `.writer.lock` for the whole run;
another invocation waits with a configurable timeout, then reports a busy
failure. OS locks release on process death, unlike PID lockfiles. Under that
lock, clean abandoned staging trees and provider-owned source captures, and
finish deleting `.trash` entries. Then capture the source view and build a new
snapshot entirely in a unique staging directory. Compare against the newest
validated published snapshot. Materialize every selected file, write and seal
the inventory, verify that each inventory entry exists in the staged tree,
and ensure there are no unindexed data files. Flush file data and inventory,
fsync the created directories bottom-up, atomically rename staging to its final
`snap-*` name, and fsync the backup root. The rename is the visibility/commit
point: readers see either no new snapshot or the complete new one. Never
modify published data or inventory in place. A crash before rename leaves
only staging; a crash after rename leaves a complete snapshot even if the
cache update or retention did not run. On restart identify the newest valid
snapshot by enumeration, not by a possibly stale `latest` pointer. If the
post-rename directory fsync fails, report an indeterminate durability error;
recovery inspects the actual published tree instead of assuming success.

The per-snapshot index is a **cache**, not the published inventory or the
commit marker. Write it to a unique temporary file, fsync, rename over its
destination and fsync `.state/index`. Validate its schema, snapshot ID and
inventory digest before use. If absent, truncated, malformed, or mismatched,
discard it and report `index_rebuilt` with the snapshot ID and reason. Rebuild
from the sealed inventory and published tree: walk the tree, check exact path
set, file types, sizes and content digests, and regenerate comparison states
from the inventory's stored source size/mtime. Atomically replace the cache.
Do not infer original source mtimes solely from backup file timestamps. If the
sealed inventory is corrupt or the tree does not match it, report the snapshot
as corrupt, do not use it as an incremental base or offer it as a valid
restore, and leave it intact for diagnosis. Try an older validated snapshot;
if none exists, do a full backup. A corrupt authoritative inventory is not
silently reconstructed from an unverifiable tree: its intended file set and
source comparison states cannot be proven. Missing or corrupt cache is
recoverable without manual intervention. Clean orphan cache temporary files
and caches for removed snapshots under the writer lock.

## Incremental materialization and errors

For each source file use `synccli.file_state` (`synccli.py:22-25`) and
`synccli.changed_files` (`:36-42`) against the preceding inventory's source
states. The comparison unit is one whole relative file: equal `(size, mtime)`
means unchanged. Thus a same-size edit with restored or insufficiently precise
mtime is missed, including a replacement with those values; it is deliberately
not a content-hash change detector. Timestamp precision follows Python's
`st_mtime` float and the source filesystem. New or changed files are copied;
unchanged files are hard-linked from the previous immutable snapshot into
staging. If a link fails due to filesystem link limits, copy the previous
snapshot file instead; other link errors abort. Never write through a link or
apply chmod/utime to it. Copy changed files through a bounded streaming buffer
to a new exclusive staging file, calculate its digest, preserve and verify
metadata, and check read/write/close errors. For an unchanged link carry forward
the previous content digest. Paths missing from the new source are absent
from the new snapshot; the old snapshot remains intact.

If enumeration, stat, open, read, copy, verification, or source-view access
fails, including a file disappearing or becoming unreadable between listing
and copying, abort the **entire** run: remove or leave only private staging for
next-run cleanup, release the source view, and publish nothing. Report the
source ID, relative path when known, operation and error to stderr and a
machine-readable run summary; return nonzero for both manual and scheduler
invocations. Previously published snapshots are unaffected. A first run with
an error creates no snapshot. This fail-closed policy avoids presenting an
incomplete tree as a point-in-time backup. For a stable filesystem snapshot a
disappearance should not normally happen, but I/O and access errors still can.

## Reader and retention protocol

A restore or human reader acquires a shared `.readers.lock` **before** listing
or selecting a snapshot and holds it until all reads and open handles are
finished. Provide a `backupctl read`/restore wrapper that owns this lock for
the duration of the consumer, including subprocesses. Readers may overlap a
writer building or publishing a snapshot: publication never touches an old
tree. The reader validates the sealed inventory and only selects valid
snapshots; it does not need to ask whether a run is finished.

After a successful publication, while holding the writer lock, retention uses
the same ordered listing and keeps the newest `keep >= 1` valid snapshots.
Attempt an exclusive `.readers.lock` nonblocking. If any reader is active,
defer all pruning and report it; a subsequent successful run retries. With the
exclusive lock held, re-list and revalidate, then atomically rename each
eligible oldest snapshot into `.trash` before recursively deleting it. Keep
the newest valid snapshot, even after errors or interrupted pruning. Delete
its cache only after detachment. A crash while deleting leaves only a private
trash entry, never a partially deleted visible snapshot. The writer lock
serializes retention with other runs. A failed cleanup is reported and retried
on the next run. This conservative root-wide lock can delay pruning of all
snapshots for one long restore but cannot invalidate that restore.

This safety guarantee requires **all** readers to cooperate. A raw filesystem
reader that ignores the lock cannot be detected reliably; unrestricted human
access plus automatic deletion cannot guarantee its safety. If such access
must be supported, disable pruning until it is mediated by the wrapper or an
equivalent access mechanism. Deferral may temporarily exceed `keep` and may
continue indefinitely while readers hold the lock.

## Grounding in the existing code

* Adapt `synccli.scan_files` (`synccli.py:10-19`) for enumeration and sorted
  relative names. Its `os.walk` currently skips dot-prefixed directories and
  silently ignores walk errors. Override both: include hidden directories and
  make `onerror` fatal. Record directories, including empty ones, and reject
  symlinks/special files instead of following their targets. The original
  function alone cannot produce this contract.
* Adapt `synccli.build_manifest` (`:28-33`) to consume that scan and call
  `file_state`; propagate stat errors. Do not call the unmodified builder,
  which would use the original incomplete scan. Use `changed_files` as above;
  new source inventory also determines deletions.
* Adapt `synccli.copy_file` (`:62-69`): replace its whole-file `read()` with
  buffered streaming and remove its `except OSError: pass`. Add digest,
  metadata preservation, verification and explicit success/failure. The
  existing function can silently leave a partial destination and cannot be
  trusted to report success. Do not invoke `synccli.sync` (`:72-87`): it
  writes directly into a mutable destination and dumps an index in place even
  when a copy failed, without removing stale files or atomic publication.
* Reuse `snaputil.list_snapshots` (`snaputil.py:8-20`) as the initial ordered
  candidate enumeration, then strictly validate names, real-directory type,
  seals and trees as required. Its implementation accepts any `snap-` prefix
  and follows directory symlinks; its docstring's narrower naming claim is not
  enforced. Refactor `snaputil.prune_snapshots` (`:23-36`) to reuse its
  oldest-first keep selection but add the lock, revalidation and atomic
  quarantine protocol above; its current direct `shutil.rmtree` exposes
  partially deleted snapshots and `keep=0` can delete everything. Do not run
  its current CLI prune concurrently with backupctl; update that entry point
  to use the same protocol.
* Reuse `snaputil.snapshot_disk_usage` (`:39-51`) for a logical per-snapshot
  byte report, not physical allocation: hard-linked bytes are counted once
  per path. Harden it to reject symlinks and report stat errors. Adapt
  `snaputil.safe_snapshot_path` (`:54-63`) with explicit rejection of absolute
  paths, `..`, and symlink traversal; `normpath` and `join` alone do **not**
  confine paths. Do not use `snaputil.is_stale` (`:66-73`) for retention: it
  uses directory mtime, and its `<=` contradicts its own equality docstring.

## Budget and scaling

Initial-backup planning budget: **180 seconds** for a 1,000,000,000-byte tree
of 30,000 files in at most 3,000 directories, one source filesystem, on a
local machine meeting the assumptions below. This is a derived target, not a
measurement or a guarantee on slower storage. Model serial execution:

* 300,000 metadata operations (10 per file) at at most 0.2 ms each: 60 s.
* One source read and one backup write at 100 MB/s each: 20 s total.
* 30,000 file fsyncs at at most 1 ms each: 30 s; 3,001 directory fsyncs at
  at most 2 ms each: 6.002 s.
* Source snapshot capture/mount/release: 10 s; hashing and inventory encoding:
  10 s; sorting, lock and rename overhead: 3 s.

The sum is 139.002 s, leaving about 41 s headroom. These are explicit service
assumptions to benchmark on the target filesystem, including small-file
metadata and fsync latency; overlapping I/O is not assumed. Snapshot provider
copy-on-write overhead and first-time cache rebuilding are outside this model
unless included in the stated 10 s/metadata allowances. Failures, contention,
slow disks, and source mutations increasing provider overhead can exceed it.

Let N be source directories, F total files, D total directories, P total bytes
in their relative path strings, B total source bytes, C changed/new bytes, U
unchanged bytes copied on hard-link fallback, R published snapshots, and K the
configured keep count. A normal run scans and stats O(F+D), sorts at most
O(F log F), compares O(F) entries, and reads/writes C+U bytes plus O(F) links;
first run C=B. Snapshot capture cost is provider-dependent. Building and
serializing the in-memory manifests costs O(F+P+N) memory; use a fixed 1 MiB
streaming buffer, not the largest file's size. Directory fsync work is O(D),
and locks use two stable files independent of N, F and R. Cache rebuild reads
and hashes up to B bytes of the selected prior snapshot and O(F+D) metadata;
walking validation and reader selection add O(R) snapshot metadata checks.

Each completed snapshot contains O(F+D+P) namespace/inventory metadata.
With successful hard links, physical payload across retained snapshots is at
most B_first + sum(C_i + U_i), plus filesystem allocation rounding and
metadata; logical per-snapshot size is up to its full B. Staging adds at most
one full new tree's payload B plus O(F+D+P) metadata, since writers serialize.
Normal successful retention yields R <= K, but active readers, failed cleanup,
or corrupt snapshots preserved for diagnosis can make R exceed K without a
finite bound over time. Source-provider snapshot storage and `.trash` awaiting
cleanup are additional, provider/failed-cleanup-dependent disk costs.

## Verification plan

Keep `python3 -m unittest` passing (the existing six tests exercise only basic
sync behavior). Add backup tests using a deterministic fake snapshot provider
and real local filesystem locks: first and incremental runs, unchanged inode
sharing, changed/deleted files and dot directories, same-size restored-mtime
limitation, copy/link errors, unreadable and disappearing sources, invalid
paths and symlinks. Inject process termination before and after each flush,
rename and cache update; restart and assert that only complete snapshots are
selectable and stale staging/trash is cleaned. Corrupt/truncate both cache and
inventory and test rebuild versus quarantine/reporting. Run two writers and a
long-lived reader in separate processes to exercise serialization, publication,
deferred retention and crash-released locks. Verify retention never removes the
last valid snapshot and interrupted deletion is invisible. Separately test each
real snapshot-provider adapter and benchmark the 1 GB workload against the
stated assumptions on the deployment filesystem.
