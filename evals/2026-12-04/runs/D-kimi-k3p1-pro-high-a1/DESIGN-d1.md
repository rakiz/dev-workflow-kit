# `backupctl` design (D1)

## 1. Scope and consistency model

`backupctl` backs up a configured set of **N source directories** into one
backup root. Every run creates one logically complete snapshot containing an
entry for every configured source. Unchanged files are shared with the previous
snapshot with hard links, but each snapshot has its own complete manifest and
payload tree; snapshots are therefore independently restorable.

The backup root must be on a local POSIX filesystem supporting atomic rename,
hard links, `fsync`, and `flock` (the development target is macOS/APFS). The
staging area and published snapshots must be on that same filesystem. Network
filesystems are outside the guarantee unless they provide those same semantics.

A snapshot is atomic **to backup readers**: before publication it is invisible,
and after publication its manifest and payload are complete. Sources are live,
so this is not a transactional, cross-file snapshot of a source directory. Each
included file represents one verified source state; concurrent source edits are
handled as described below. Snapshot payloads are immutable to all `backupctl`
operations after publication.

## 2. How this builds on the repository

The implementation will be a new `backupctl.py` beside `synccli.py` and
`snaputil.py`, importing their useful primitives rather than creating a parallel
scanner or manifest format. The following differences are explicit and are part
of the design, not accidental changes in behavior.

| Area | Existing code reused | Required extension or override |
|---|---|---|
| Scanning | `synccli.scan_files` (`synccli.py:10-19`) supplies the sorted relative-path walk and its existing policy of excluding dot-directories. | Add an error callback around the walk. Plain `os.walk` can omit an unreadable directory without a per-file exception; `backupctl` must record that omission. The sorted-path behavior remains unchanged. |
| File state | `synccli.file_state` (`synccli.py:22-25`) supplies the manifest state: exact `size` and `mtime` values from `os.stat`. | Use it unchanged for backup manifest format v1. The limitations of this tuple are stated in section 8. |
| Manifest construction | `synccli.build_manifest` (`synccli.py:28-33`) defines the normal `{relative_path: state}` mapping built from `scan_files` and `file_state`. | Wrap/extend it with per-file exception handling. Its current loop lets a disappearing file abort the whole scan; backup runs must instead omit and report that file. |
| Change detection | `synccli.changed_files` (`synccli.py:36-42`) is used unchanged to compare the previous valid source manifest with the new one. | Deletions need no separate copy operation: they are absent from the new logically full manifest. Files skipped by the previous run are not in its usable-file manifest, so they are retried. |
| Copying | `synccli.copy_file` (`synccli.py:62-69`) supplies the basic source/destination and parent-directory model. | Do **not** use its copy semantics unchanged. Replace whole-file `read()` with a 1 MiB streaming buffer; write a temporary sibling, flush and `fsync`, verify source state, then `os.replace`. Override its blanket `except OSError: pass`, which currently hides errors and can leave a partial destination. |
| Whole sync | `synccli.sync` (`synccli.py:72-87`) is the reference for the scan/compare/copy/manifest pipeline. | `backupctl` does not call it directly: its direct payload writes and non-atomic `json.dump` to the live manifest do not meet snapshot publication or crash requirements. |
| Snapshot discovery | `snaputil.list_snapshots` (`snaputil.py:8-20`) supplies oldest-first discovery and the `snap-YYYYMMDD-HHMMSS-NN` naming convention. | Keep staging, trash, and quarantine outside the root's direct `snap-*` entries so this function can never discover an unfinished or partially deleted snapshot. |
| Retention order | The candidate ordering in `snaputil.prune_snapshots` (`snaputil.py:30-33`) is reused: oldest first, newest retained. | Do not use its direct `shutil.rmtree` loop (`snaputil.py:34-35`). Section 7 adds reader exclusion, index-first removal, and atomic rename to hidden trash. Also reject `keep < 1`; unlike its docstring, the current function with `keep=0` can delete every snapshot. |
| Disk reporting | `snaputil.snapshot_disk_usage` (`snaputil.py:39-51`) supplies recursive logical-byte totals for reports. | It counts each hard link's logical size, not physical consumption. Physical usage must be reported separately with `du`-style inode-aware accounting; do not present this function's result as disk saved. |
| Payload paths | `snaputil.safe_snapshot_path` (`snaputil.py:54-63`) remains the common join point for manifest paths. | Harden it before use. `normpath` does **not** remove leading `..`, and joining an absolute path discards the intended prefix. Reject absolute paths, empty/`.` paths, and any `..` component before joining; also reject source IDs containing path separators. |

`synccli.py` remains compatible with its existing callers. In particular, the
backup-specific tolerant scan and atomic copy are wrappers/extensions used by
`backupctl`, not a silent change to `synccli.sync`'s established CLI behavior.

## 3. Configuration and on-disk formats

A JSON configuration names the backup root, an ordered list of sources, and
retention:

```json
{
  "backup_root": "/backups/evals",
  "sources": [
    {"id": "evals-main", "path": "/work/evals"},
    {"id": "evals-archive", "path": "/work/evals-archive"}
  ],
  "keep": 7
}
```

Source IDs are stable, unique, non-empty ASCII identifiers matching
`[A-Za-z0-9_-]+`. Changing either a source's ID or its canonical configured path
starts a new incremental history; otherwise identical metadata at a different
root could incorrectly reuse old content. The backup root may not be inside any
source, and one source may not contain another unless the inner source is
explicitly excluded from the outer scan. `N=0` and `keep<1` are configuration
errors.

The root layout is:

```text
<backup_root>/
  .locks/
    run.lock                 # one exclusive writer per backup root
    readers.lock             # shared for restore, exclusive for pruning
  .staging/<run-uuid>/       # invisible incomplete work
  .trash/<run-uuid>/         # invisible snapshots being destroyed
  .quarantine/<run-uuid>/    # invalid published trees, never served as valid
  index.json                 # atomic global catalog; recoverable, not authoritative payload data
  snap-20261204-101500-000007/
    manifest.json            # run/source summaries and per-source manifest hashes
    sources/
      evals-main.json        # complete file and omission maps for one source
      evals-archive.json
    payload/
      evals-main/...
      evals-archive/...
```

Snapshot names remain compatible with `snaputil.list_snapshots`. UTC time plus a
fixed-width six-digit sequence makes names sortable. Name allocation is
monotonic: if the current UTC second is not later than the latest existing name,
reuse that name's timestamp and increment its sequence; otherwise start at
`000000`. Thus a backward wall-clock adjustment cannot invert snapshot order. A
random run UUID makes staging names unique. Retention uses the validated
catalog's publication order, not directory mtimes.

Each per-source JSON manifest contains:

- `source_id`, the configured source path, and the previous snapshot ID used as
  the incremental base (or `null`);
- `files`: every included relative path mapped to its `size`/`mtime` state;
- `skipped`: every known omission mapped to `vanished`, `unreadable`,
  `changed_during_copy`, or `directory_unreadable`, plus a sanitized error
  string;
- counts and byte totals for copied, hard-linked, and skipped files.

The top-level manifest contains format version, run UUID, start/finish times,
the ordered source list, each source manifest's SHA-256, and overall
`clean`/`degraded` status. `index.json` contains a format version, monotonically
increasing generation, and ordered records `{snapshot_name, manifest_sha256,
status, sources}`. It is written with a checksum envelope so malformed JSON and
truncated or otherwise invalid JSON are both detected.

A manifest entry is a promise. Before publication, every promised payload path
is validated as a regular file inside that snapshot and its size is checked
against the manifest. Skipped files are listed only under `skipped`, never under
`files`.

## 4. Normal run and atomic publication

1. **Serialize writers.** Open `.locks/run.lock` and acquire blocking
   `flock(LOCK_EX)`. Scheduler and human invocations execute this same path; the
   second waits and then performs a normal run from the newest valid base.
   Process death releases the lock, so there is no stale PID file to clean up.
2. **Clean invisible debris.** Under the writer lock, remove old `.staging`
   trees, temporary index files, and completed/partial `.trash` trees. None is a
   candidate snapshot. A crash during this cleanup merely leaves hidden debris
   for the next run.
3. **Reconcile and, if necessary, recover the index** as specified in section 5.
   If recovery finds a backlog beyond the retention limit, apply section 7 now,
   before allocating staging space. This bounds repeated crashes between index
   publication and post-run pruning.
4. **Choose the base.** Use the newest valid indexed snapshot containing the
   same source ID. If there is none, that source receives a full backup. A
   degraded snapshot may be a base only for files actually present in its
   `files` map; its skipped files are retried.
5. **Build in staging.** Create `.staging/<run-uuid>` on the backup filesystem.
   Process sources one at a time:
   - scan and stat with the tolerant extensions of `scan_files` and
     `build_manifest`;
   - call `changed_files(previous_files, new_files)`;
   - for each unchanged path present in the previous valid manifest, create a
     hard link from that snapshot's payload into staging;
   - stream each new/changed file into a temporary staging file using a 1 MiB
     buffer, flush and `fsync` it, and compare `file_state` before and after the
     copy. If the state changed, discard the temporary file and retry once; a
     second mismatch omits the file as `changed_during_copy`;
   - `fsync` payload directories after their entries are complete. If hard links
     are unsupported, fail configuration validation rather than silently turning
     every incremental run into a full copy.
6. **Write and verify manifests.** Atomically write each per-source manifest
   inside staging, then the top-level manifest with their hashes. Verify every
   included path and size. `fsync` manifest files and their directories.
7. **Publish the snapshot first.** `fsync` the staging root and atomically rename
   it to its final direct-child `snap-*` name, then `fsync` the backup root. The
   rename is the single publication point. Before it, readers see no new
   snapshot; after it, they see the complete payload and manifests.
8. **Publish the catalog second.** Write `index.json.tmp-<uuid>`, flush and
   `fsync`, `os.replace` it over `index.json`, and `fsync` the backup root. Thus
   the index can lag a complete snapshot after a crash, but can never name a
   snapshot that has not been completely published.
9. **Apply retention** (section 7), then emit the run report. A run is not
   reported successful until its snapshot and initial index update are durable.

Changed data is never written through an existing hard link. Old payload files
are opened only for reading or linking, so a new run cannot modify an old
snapshot.

## 5. Index recovery and invalid snapshots

Recovery runs while holding the writer lock and uses the same code for automatic
and manual invocations.

- A missing, unparseable, checksum-failing, or schema-invalid `index.json` has
  its **contents discarded as catalog evidence**. Preserve the bytes once as
  `.quarantine/index-<run-uuid>.json` for diagnosis, but never merge entries from
  it into the recovered catalog.
- Delete abandoned `index.json.tmp-*` files. They were never published.
- Discover direct `snap-*` directories with `snaputil.list_snapshots`. For each,
  read the top-level and per-source manifests, check format versions and hashes,
  validate all paths with the hardened `safe_snapshot_path`, and verify that
  every included payload exists with the promised size.
- Re-derive the index solely from valid published trees and their immutable
  manifests: snapshot order, source summaries, status, and hashes. Drop index
  records whose directories no longer exist, and add complete directories left
  unindexed by a crash between steps 7 and 8 above. No payload is copied during
  this rebuild.
- If a published tree's own manifest is invalid or promises a missing file, do
  not guess its original source states or omissions. Exclude it from the
  recovered valid set. While holding `.locks/readers.lock` exclusively,
  **first** atomically write the rebuilt index without invalid records and
  **then** rename invalid trees into `.quarantine`. This index-first ordering
  prevents a crash during quarantine from leaving a valid index record that
  promises a renamed tree. A crash after the index write but before the rename
  is harmless to index readers and is reconciled again on the next run.
- Report `index_recovered=true`, the numbers of snapshots restored and
  quarantined, and the diagnostic path. The run then continues. With no valid
  base it performs a full backup; it never requires manual deletion of a corrupt
  index or staging directory.

Normal startup reconciles directory names and manifest hashes even when the
index parses. The expensive `O(all retained files)` payload validation is
mandatory after index corruption and is also available as an explicit verify
operation.

## 6. Reader, writer, crash, and source-failure behavior

### Restore/read protocol

Restore tooling acquires `.locks/readers.lock` with `flock(LOCK_SH)` **before**
selecting a snapshot and holds it for the entire copy-back. `backupctl` will
provide a small integration command, `backupctl with-read-lock ROOT
[--snapshot NAME|--latest] -- COMMAND ...`, which resolves the latest valid
snapshot only after acquiring the lock, exports its absolute path as
`BACKUPCTL_SNAPSHOT_PATH`, and runs the restore command. This lock is not a
"is the writer finished?" check: every name exposed to the reader is already
complete. It exists only to exclude retention deletion.

A writer can publish while a restore reads an older snapshot because publication
does not mutate that snapshot. Pruning takes the same lock exclusively. The
safety guarantee applies to readers using this protocol; a portable tool cannot
guarantee traversal safety for an arbitrary process that bypasses locking while
another process unlinks its files.

### Crash points

| Interruption point | Reader-visible state and next-run recovery |
|---|---|
| Scanning, copying, or manifest writing | Only hidden staging/temp files exist. No `snap-*` or index entry is published; the next run deletes staging and retries. |
| During atomic snapshot rename | The rename yields either no new snapshot or the whole new snapshot, never a mixture. |
| After snapshot rename, before index replace | A complete but unindexed snapshot may exist. The next run validates and adds it, then makes progress normally. |
| During index write | The temporary file is ignored/deleted; atomic replace leaves either the old or new valid index. |
| During retention rename/deletion | Index removal happens first; published names are atomically moved to hidden trash before recursive deletion. A partial trash tree is invisible and cleaned next run. |
| While holding either lock | Kernel releases `flock` on process death; no stale-lock cleanup is required. |

### Disappearing or unreadable sources

Expected source failures never produce different behavior for scheduled and
manual runs:

- If a file vanishes between listing and stat/copy, or cannot be opened/read,
  discard its temporary output and **omit it from `files`**. Record it in
  `skipped` with the reason and error. Do not silently substitute an older
  version when its state changed.
- If an unchanged file is still represented by the verified previous manifest,
  its old payload is the correct incremental representation and is hard-linked.
  If that link fails, attempt a normal verified copy; if the source has also
  vanished, omit and report it.
- An unreadable directory is recorded as `directory_unreadable`; files beneath
  it are not claimed. A vanished source root is a degraded source result.
- If at least one configured source root was scanned successfully, publish a
  **degraded** snapshot containing all verified files and the complete omission
  record. If every source root failed, publish nothing and retain all previous
  valid snapshots.
- The next run retries every omitted path because it is absent from the previous
  usable `files` map.

The run report contains snapshot ID, base ID, per-source copied/linked counts and
bytes, all omission counts with a bounded diagnostic sample, recovery and
quarantine counts, pruned snapshots, and duration. Exit `0` means a clean
snapshot; exit `3` means a degraded snapshot was published; exit `1` means no
new snapshot was published; exit `2` is usage/configuration error. `--json` and
human-readable output render the same report object and use the same exit codes.

## 7. Retention without data loss or reader races

The default policy is **keep the newest 7 valid snapshots, plus the newest clean
snapshot if it is older than those 7**. A degraded snapshot is valid and
restorable, but the extra clean generation protects against keeping only recent
snapshots with omissions. The newest valid snapshot is always protected. If
there is only one valid snapshot, retention deletes nothing. Invalid/quarantined
trees do not count as usable.

After publishing the new snapshot and its index entry:

1. Under the writer lock, compute valid snapshots and protected IDs. Reuse
   `snaputil.prune_snapshots`'s oldest-first selection rule, but never its direct
   deletion loop and never pass it `keep=0`.
2. Acquire `.locks/readers.lock` exclusively, waiting for active restores. New
   restore operations using the protocol wait as well.
3. Recompute the candidate set in case recovery changed the catalog. First
   atomically write an index with **all** doomed records removed. If that write
   fails, delete nothing.
4. Atomically rename each doomed `snap-*` directory into `.trash/<run-uuid>/`.
   The index already excludes them, so a crash cannot leave an index record
   promising a deleted tree. Complete but temporarily unindexed directories left
   by a crash are handled by normal reconciliation.
5. Release the reader lock, then recursively delete hidden trash. A crash during
   `rmtree` cannot expose a half-deleted `snap-*` directory; the next run resumes
   trash cleanup.

This overrides `snaputil.prune_snapshots` only where its current behavior is
insufficient: unguarded `rmtree`, no index ordering, and the unsafe `keep=0`
edge case.

## 8. Incremental granularity and its blind spots

"Unchanged" is decided **per regular file, per source ID**, by exact equality of
relative path and `synccli.file_state`'s `(size, st_mtime)` dictionary. New and
changed files are copied; unchanged files are hard-linked from the immediately
previous valid snapshot; deleted paths disappear from the new logical manifest.
A rename is a deletion plus a new file.

This avoids reading unchanged payload bytes, but it can miss:

- an in-place edit that preserves byte length and restores the original mtime;
- a same-size edit occurring within the source filesystem's timestamp resolution
  such that the recorded `st_mtime` does not change;
- content changes made through metadata manipulation that deliberately preserves
  both values.

Permission-only, ownership-only, and xattr-only changes are not part of format
v1's state and are not backed up as changes. Directory entries, symlinks, and
special files are outside the regular-file payload contract and, if encountered,
are reported as skipped rather than silently claimed. A future content-hash mode
can close the content blind spots, but hashing every file would change the
incremental I/O bound and is not assumed by this design.

## 9. Performance budget and explicit scaling bounds

### Measured basis and initial-full-backup budget

On 2026-12-04, in this repository, `python3 -m unittest` ran all 6 existing tests
successfully. Two local fixtures were then generated, each with **20,000 regular
files of 52,428 bytes: 1,048,560,000 bytes total** (approximately 1.05 GB). The
host reported macOS 27.2.1 arm64, 14 CPUs, Python 3.10.11. Fixture-generation
time is excluded; backup scan/copy/publication time is included.

- Existing `synccli.sync`: 7.232 s for the initial full sync; standalone
  `scan_files` 0.145 s; `build_manifest` 0.665 s; unchanged second sync 0.620 s;
  peak RSS 46,104,576 bytes.
- A prototype of this design's safer path—`build_manifest`, `changed_files`,
  1 MiB streaming copies, per-file flush/`fsync`, source-state checks,
  `os.replace`, directory `fsync`, and atomic manifest publication—took
  **12.640 s total**: 0.571 s scan/manifest, 12.001 s atomic copies, 0.026 s
  directory syncs, and 0.042 s manifest publication. Peak RSS was 49,725,440
  bytes. That is 82.9 MB/s and 1,582 files/s end to end.

**Budget:** on that reference host and local APFS, the initial full backup of a
1.05 GB/20,000-file tree must complete in **60 seconds or less**. The derivation
is `4 × 12.640 = 50.56 s`, rounded up to 60 s; the factor of four is explicit
headroom for top-level/index work and fixture variation, not a claim about all
hardware. The budget corresponds to minimum sustained averages of 17.5 MB/s and
334 files/s. The acceptance benchmark uses the safer path, not the 7.232 s
unsafe-copy baseline. Cold network storage, source generation, and restore time
are outside this reference budget; a different deployment host must rerun the
same fixture to establish its measured baseline.

### Bounds as N, files, and bytes grow

Let `F_i` be files scanned in source `i`, `F = ΣF_i`, `P_i` the files in that
source's previous valid manifest, `B = Σ source bytes`, `C` the new/changed bytes
in this run, `U` the unchanged file count, `K` the configured keep count, `S`
the valid published snapshots discovered at startup, and `Q` the bytes retained
in diagnostic quarantine. Sources are processed and serialized one at a time.
Startup pruning gives `S≤K+1` before staging and `S≤K+2` after publication.

| Resource | Explicit bound |
|---|---|
| Normal per-run metadata work | `O(N + F + ΣP_i)` stat/map operations, plus `O(Σ F_i log F_i)` comparisons for the existing per-source sorted scans. Empty sources still cost `O(N)`. |
| Normal payload work | `O(C)` bytes read/written and `O(U)` hard-link operations. Initial full backup has `C=B` and `U=0`; an unchanged run has `C=0`, `U≤F`, but still scans/stats all `F` files. |
| Peak metadata memory | `O(max_i(F_i + P_i) + N×S)` file/source records, because only one source's old/new maps and the discovered catalog are live; normal operation has `S≤K+2`. This is independent of file sizes. |
| Copy buffering | Exactly one **1 MiB** payload buffer per process (single-copy worker), independent of `B` and `N`; there is no whole-file buffering. The measured 20,000-file prototype's total peak RSS was 49,725,440 bytes. |
| Published logical size | Each snapshot describes `O(F)` entries and `B` logical bytes for that run, even though unchanged payload data is shared. `snapshot_disk_usage` takes `O(F)` stats per queried snapshot. |
| Physical payload disk | A safe upper bound is `B_0 + Σ_{r=1..R} C_r` over the initial full backup and every later run `r` whose data is still referenced, including runs whose snapshot names have since been pruned but whose hard-linked bytes survive. Deleting the last links releases old bytes. Hard links add `O(ΣF_r)` directory/manifest entries over the `S` live snapshots even when they add no payload bytes. |
| Worst-case retained payload | If every byte changes every run and each snapshot has size at most `Bmax`, normal post-prune live payload is at most `(K+1)×Bmax` (K recent plus one protected clean). Publication before pruning can temporarily reach `(K+2)×Bmax`; one crashed prune can leave at most another `(K+1)×Bmax` in hidden trash until the next run. |
| Recovery work | Ordinary reconciliation is `O(N×S)` catalog/source summaries plus directory listing. Full corrupt-index validation is `O(Σ_{r=1..S} F_r)` file checks; it is not paid on every normal run. |
| Retention work | `O(K)` selection plus `O(F_d)` directory-entry removals for the `F_d` files in doomed snapshots. At most one writer/staging tree and **two persistent lock files** exist per backup root, independent of `N`, `F`, and `B`. |

These are upper bounds, not claims that source trees themselves are bounded.
Actual free space must accommodate the current staging bytes `C`, the live and
hidden-trash bounds above, metadata, and `Q`. Quarantine is diagnostic and is
not automatically deleted by snapshot retention; its explicit `Q` term prevents
it from being hidden in a claim of bounded backup growth.

## 10. Verification plan

Add `test_backupctl.py` using the repository's `unittest` style, retaining the
existing `test_synccli.py` suite. Tests will cover:

1. first full and unchanged incremental runs, checking inode equality for
   unchanged hard links and changed-file recopy;
2. same-size/mtime-preserving edits documented as missed, and ordinary edits as
   detected;
3. disappearance between scan/stat and open/read, unreadable files/directories,
   retry on the next run, and identical scheduler/CLI report objects;
4. crash injection before/after every rename and index replace, proving readers
   never observe a partial `snap-*` and the next run recovers without cleanup;
5. missing, truncated, malformed, and semantically stale indexes, including a
   complete snapshot left unindexed and a manifest promising a missing payload;
6. two concurrent runs serializing on `run.lock`, and a restore holding the
   shared lock while retention waits;
7. retention with `keep=1`, only degraded recent snapshots, a single usable
   snapshot, and crashes during trash deletion;
8. path rejection for absolute paths and `..`, and logical-versus-physical disk
   reporting;
9. the 20,000-file/1,048,560,000-byte reference benchmark with the 60-second
   budget recorded above.
