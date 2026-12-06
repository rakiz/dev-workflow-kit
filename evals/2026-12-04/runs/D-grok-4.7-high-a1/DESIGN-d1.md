# DESIGN — `backupctl` (fixture D1)

Design only. No implementation in this document. `backupctl` ships next to
`synccli.py` and `snaputil.py` and calls them; it does not re-implement the
pieces those modules already get right, and it does not silently inherit
the pieces they get wrong.

## 1. Job

`backupctl` backs up a configured set of directories (the evals result
trees). A run produces one **snapshot**: a point-in-time copy of every
configured directory, stored under a backup root, named

```
snap-YYYYMMDD-HHMMSS-NN
```

which is the only shape `snaputil.list_snapshots` (`snaputil.py:8-20`)
recognizes (`snap-` prefix, directory, sorted oldest-first by name). `NN`
is a two-digit run sequence so two runs that start in the same second still
sort. A snapshot is either published or it does not exist as that name.
There is no third state a reader can observe.

Config is one JSON file, default `backupctl.json` beside the tool:

```json
{
  "backup_root": "/var/backups/evals",
  "directories": [
    {"name": "results", "path": "evals/results"},
    {"name": "traces",  "path": "evals/traces"}
  ],
  "keep": 14
}
```

`name` is a single path segment (no `/`, no `.` prefix, no `..`). It is the
directory the snapshot stores that source under, so two sources never
collide and a renamed source path does not look like a deletion. `keep` is
the retention count passed to pruning (section 7).

CLI:

| command | effect |
|---|---|
| `backupctl run [--config PATH]` | take one snapshot, then prune |
| `backupctl list [--config PATH]` | print `snaputil.list_snapshots` plus `snaputil.snapshot_disk_usage` per name |
| `backupctl prune [--keep N] [--config PATH]` | retention only |

Exit codes: `0` complete snapshot published; `2` published but one or more
sources had vanished or unreadable files (section 6); `3` nothing published
(lock held, config error, or the run died before publish — a dead process
does not return this, the next process observes it). Scheduler and human
invoke the same `run` entry point. There is no second code path.

## 2. On-disk layout

```
<backup_root>/
  backupctl.lock                  # run lock, never a snapshot
  index.json                       # published catalog, atomic replace
  index.json.tmp-<pid>-<seq>      # private scratch, ignored by readers
  staging-<pid>-<seq>/            # private scratch, ignored by readers
    <source-name>/<relpath>       # files copied this run
    .snapshot_manifest.json       # per-source manifests, one object
  snap-YYYYMMDD-HHMMSS-NN/        # published; readers may open this
    <source-name>/<relpath>
    .snapshot_manifest.json
```

Two naming rules do all the concurrency work:

1. A published snapshot is a directory whose name matches
   `snap-` + digits. `snaputil.list_snapshots` (`snaputil.py:17-19`)
   already ignores everything else, so `staging-*`, `backupctl.lock`,
   and `index.json` are invisible to listing, pruning, and
   `snapshot_disk_usage`. Scratch names are not an accident of
   prefixing; they are how this code's existing filter becomes the
   publication gate.
2. Publication is one `os.rename` of `staging-<pid>-<seq>` onto
   `snap-...`. On this platform (Darwin, POSIX rename) rename of a
   directory within one filesystem is atomic: a reader either sees the
   old name or the new name, never a half-moved tree. The staging
   directory is created with `os.makedirs` under `backup_root`, so it is
   on the same filesystem by construction. `backupctl` refuses to start
   if `backup_root` is not a directory on a local filesystem (no
   `stat` of a mount that would make rename non-atomic is available
   portably; the check is "staging and backup_root share
   `os.stat().st_dev`").

Readers (restore tooling, a human, the next run) open only names returned
by `snaputil.list_snapshots`. They never open `staging-*`. That is the
whole "a reader never asks whether the run finished" property: the name
the reader is allowed to see does not exist until the tree and its
manifest are complete.

### 2.1 Snapshot manifest

`.snapshot_manifest.json` inside a snapshot is the publication record for
that snapshot. It is written and `fsync`'d before the publishing rename.
Schema:

```json
{
  "format": 1,
  "created": "2026-12-04T18:00:00Z",
  "sources": {
    "results": {
      "src": "evals/results",
      "files": {
        "run1/score.json": {"size": 120, "mtime": 1733330000.0, "sha256": "<hex>"}
      },
      "missing": ["run1/gone.log"],
      "unreadable": []
    }
  }
}
```

`files` is the set the snapshot actually contains. `missing` and
`unreadable` are recorded, not copied (section 6). A reader that trusts
the manifest trusts a file that was `fsync`'d before the directory became
visible. The manifest is never updated in place after publication.

### 2.2 Index

`index.json` is a catalog of published snapshots, newest last:

```json
{
  "format": 1,
  "snapshots": [
    {
      "name": "snap-20261204-180000-01",
      "sources": {
        "results": {
          "run1/score.json": {"size": 120, "mtime": 1733330000.0, "sha256": "<hex>"}
        }
      }
    }
  ]
}
```

It is a cache of what the tree already says, plus the sha256 that the
tree's bytes hash to. It is not the source of truth for "which snapshots
exist" — `snaputil.list_snapshots` is. Recovery (section 5) re-derives
membership from the tree and re-hashes when the index is missing or
corrupt. The index exists so an incremental run does not re-hash every
unchanged file (section 8).

Write protocol for the index, every time, including recovery:

1. Write `index.json.tmp-<pid>-<seq>` in full.
2. `flush` + `os.fsync` on that fd.
3. `os.rename` onto `index.json`.

Same pattern `sync` does not use. `synccli.sync` (`synccli.py:85-86`)
opens `dst_root/.sync_manifest.json` with mode `"w"`, which truncates,
then `json.dump`s. A kill between truncate and close leaves a zero-length
or partial manifest that the next `json.load` (`synccli.py:79`) raises on.
`backupctl` overrides that write. It does not call `sync` (section 4), so
the override is "do not use `synccli.sync`'s manifest write", not a patch
inside it.

## 3. Locking: two runs, and a reader

### 3.1 Run lock

One run at a time, across scheduler and human. The lock is
`backup_root/backupctl.lock`, taken with `fcntl.flock(LOCK_EX | LOCK_NB)`
on an fd held open for the whole run (acquired before staging is created,
released when the process exits — the kernel drops the flock). Non-blocking:
if the lock is held, `run` exits `3` and prints `busy`. No stale-lock file
to clean up, because the lock is the fd, not the file's existence. The
file is created `O_CREAT` and left in place; its contents are unused.

This is the collision rule. Two `run`s cannot interleave copies, cannot
both publish, cannot both prune. A restore does not take this lock.

### 3.2 Readers vs a writer

A restore reads a published snapshot while a run may be writing a new one.
They do not share directories:

- The writer creates and fills only `staging-<pid>-<seq>/`.
- The publishing rename makes that directory appear under a `snap-` name
  in one step. After that rename the writer never opens the snapshot
  again (prune deletes whole old snapshots; it does not modify the one
  just published, and it does not modify any snapshot a reader was handed
  except by deleting a different, older one — section 7).
- A reader resolves paths with a **fixed** join, not
  `snaputil.safe_snapshot_path`. That function (`snaputil.py:54-63`)
  documents that `..` is "normalized away" and that the result "never
  points outside" the snapshot. Both claims are false. `os.path.normpath`
  keeps leading `..` (`normpath("../etc/passwd") == "../etc/passwd"`), and
  `os.path.join(root, name, "/etc/passwd")` returns `/etc/passwd` because
  join discards previous parts when a component is absolute. Verified in
  this tree. `backupctl` therefore does not call `safe_snapshot_path` for
  any path it will open. The replacement, used by restore documentation
  and by `backupctl`'s own index rebuild when it re-reads a snapshot, is:

  reject `rel` if it is absolute, if `os.path.normpath(rel)` starts with
  `..` or equals `..`, or if any segment is `..` or empty; then join under
  the snapshot directory and confirm the absolute result is still inside
  that directory (`os.path.commonpath`). This is an override of
  `snaputil.safe_snapshot_path` (`snaputil.py:54-63`), reason: the helper
  does not confine the path.

A reader that already has a file open keeps that fd if prune unlinks the
directory out from under it (section 7). A reader that has not opened the
snapshot yet simply does not see a name `list_snapshots` no longer
returns. No reader ever observes a mix of two runs inside one snapshot
name, because a snapshot name is bound to one staging tree by one rename
and is never written after that.

### 3.3 What is not locked

`fcntl.flock` is per-filesystem advisory and is not taken by restore.
Restore is safe without it only because it never opens `staging-*` and
never writes. A human `rm -rf` of a snapshot is outside the contract; the
next run's index recovery (section 5) treats a missing snapshot directory
as "not published" and drops it from the rebuilt index.

## 4. What is reused, and what is overridden

| need | use | do not use | why |
|---|---|---|---|
| list published snapshots | `snaputil.list_snapshots` (`snaputil.py:8-20`) | — | prefix filter is the publication gate |
| byte size of one snapshot | `snaputil.snapshot_disk_usage` (`snaputil.py:39-51`) | — | `list` reporting only |
| which old names to delete | the selection in `snaputil.prune_snapshots` (`snaputil.py:30-33`): `names[:len(names)-keep]` | the `shutil.rmtree` call at `snaputil.py:35` | selection is right; deletion is not safe while a reader is inside the tree, and `keep=0` deletes every snapshot including the newest (verified: `prune_snapshots(root, 0)` removed all three dirs). Override: `backupctl` deletes via section 7, and refuses `keep < 1` |
| walk a source | `synccli.scan_files` (`synccli.py:10-19`) | — | sorted relative paths; skips dot-directories (`synccli.py:14`) |
| size + mtime fingerprint | `synccli.file_state` (`synccli.py:22-25`) | as the *only* change test | see section 8 |
| "which paths differ" | `synccli.changed_files` (`synccli.py:36-42`) | — | compares size+mtime dicts for equality; new paths included; paths present only in the old manifest are not returned, which is what we want for the copy set (deletions are computed separately) |
| copy one file | the parent-create in `synccli.copy_file` (`synccli.py:64`) | the body, `synccli.py:65-69` | `copy_file` reads the whole file into memory (`fsrc.read()`), swallows every `OSError` including `ENOENT` after a parent was already created (`pass` at line 69), and does not fsync. A vanished source leaves an empty parent dir and a success-shaped return. Override: section 6 copier |
| full sync | — | `synccli.sync` (`synccli.py:72-87`) | one destination, truncating manifest write, no lock, no staging, no publish barrier, swallows copy errors, treats the manifest as truth with no recovery. `backupctl` does not call it |
| stale-item helper | — | `synccli.collect_stale` (`synccli.py:45-59`) | not used. It walks items by index and returns paths whose `fresh` flag is false. Snapshot lifetime is name-order plus `keep`, not a fresh-flag. Also not used: `snaputil.is_stale` (`snaputil.py:66-73`), whose body returns `st_mtime <= ref_epoch` while its docstring says equal is not stale. Verified: equal mtime returns `True`. Retention does not consult mtime |
| path confinement | local `confine(backup_root, snapshot_name, rel)` as specified in section 3.2 | `snaputil.safe_snapshot_path` | helper does not confine |

Dot-directories: `scan_files` drops any directory whose name starts with
`.` (`synccli.py:14`) and does not drop dot-files. `backupctl` keeps that
behavior and documents it: a source file named `.foo` is backed up; a
source directory named `.git` or `.sync_manifest.json`'s parent if it were
a dot-dir is not walked. The snapshot's own `.snapshot_manifest.json` lives
in the snapshot, not in the source, so the skip does not hide it.
`backupctl` does not override the skip. Eval result trees that store state
in a dot-directory will not be in the snapshot; that is the existing
scanner's contract, adopted on purpose so change detection and scanning
share one walk rule.

`changed_files` does not report deletions. `backupctl` computes deletions
itself: `set(previous_files) - set(scan_files(src))`. Those paths are
recorded in the new manifest as absent (not copied, not present). They are
not passed to the copier.

## 5. Crash, and a corrupt index

A run is a sequence of states. A kill at any point lands in one of them.
The next run, after taking the lock, does recovery before it creates its
own staging directory.

| state at death | what a reader sees | what the next run does |
|---|---|---|
| lock held, nothing written | previous snapshots only | lock is gone (fd closed on death); proceed |
| `staging-<pid>-<seq>/` partial, no manifest, not renamed | nothing new (`list_snapshots` ignores `staging-`) | delete every `staging-*` whose name is not this process's own (section 5.1) |
| staging complete, manifest fsync'd, rename not done | nothing new | same: staging is unpublishable by a later process, because its name embeds a dead pid. Delete it |
| rename done, index not yet replaced | the new snapshot is visible and complete, including its manifest | rebuild index from the tree (section 5.2); do not recopy |
| index tmp file left behind | readers do not open `index.json.tmp-*` | delete `index.json.tmp-*`, then rebuild if `index.json` fails to parse |
| prune started, one old snapshot half-deleted | that snapshot's name may still appear until `rmtree` finishes; a half-deleted published name is the one case a reader can see a damaged tree | section 7 makes prune rename-aside before delete, so a half-deleted tree is under `deleting-*`, which `list_snapshots` ignores. Next run finishes the `rmtree` of any `deleting-*` |

There is no manual cleanup step. Scratch is identifiable by prefix, and
prefixes are excluded by the helper the readers already use.

### 5.1 Scratch reaping

Under the lock, before creating staging:

- `shutil.rmtree` every direct child of `backup_root` named `staging-*` or
  `deleting-*`.
- `os.remove` every direct child named `index.json.tmp-*`.

A live run holds the lock, so its own staging directory cannot be reaped
by a second run. Pid in the name is diagnostic, not the safety mechanism.
The lock is.

### 5.2 Index recovery

`index.json` is loaded with `json.load`. Any failure — missing file,
`JSONDecodeError`, truncated object, `format` not `1`, a `snapshots` entry
whose `name` is not in `snaputil.list_snapshots`, a name in
`list_snapshots` that is absent from `snapshots` — is the same event:
**discard the index contents and re-derive**.

Re-derive:

1. `names = snaputil.list_snapshots(backup_root)`.
2. For each name, open `<name>/.snapshot_manifest.json` through the
   confine check. If it parses and `format == 1`, its `files` map (with
   sha256) becomes that snapshot's index entry. This is the common case
   after a kill between publish and index rename: the manifest was
   fsync'd first, so no re-hash is required.
3. If the manifest is missing or corrupt, the snapshot directory is still
   published (a reader can see it) but `backupctl` cannot trust a file
   list. The run re-walks the snapshot with `synccli.scan_files` on
   `<backup_root>/<name>/<source>` for each configured source name that
   exists as a subdirectory, computes sha256 of each file, and writes
   that as the entry. Cost is one full read of that snapshot, paid once,
   then the rebuilt index is published with the atomic write in section 2.2.
4. A published snapshot whose manifest is corrupt is **not deleted**.
   Deleting it could be deleting the only good copy of the bytes. It is
   reported as `index rebuilt, manifest unreadable: <name>`, and its
   re-derived file map is stored in the new index without sha256s taken
   from the bad manifest (the hashes are computed in step 3).
5. Names in the old index that `list_snapshots` does not return are
   dropped. They were pruned, or a human removed them. Not an error.
6. The run prints `index recovered: discarded <reason>, re-derived N
   snapshots, re-hashed M`. Then it continues with the incremental run.
   Recovery does not itself publish a snapshot.

What is never done: splicing a half-parsed index with a new entry,
truncating `index.json` in place, or treating a missing index as fatal.

## 6. A source file disappears or is unreadable

Listing and copying are not atomic against the source. The source is a
live evals tree. The contract, identical for scheduler and human because
both call `run`:

1. `synccli.scan_files(src)` then `synccli.file_state` per path builds the
   candidate map. `file_state` raises `FileNotFoundError` if the file
   vanished between walk and stat (`os.stat` at `synccli.py:24`). Catch
   that, record the relative path in `missing`, do not copy it.
2. The copier (override of `synccli.copy_file`) opens the source `rb`,
   reads in 1 MiB chunks, writes to `staging/.../<rel>`, `flush` +
   `fsync`, then hashes the bytes it wrote (hash computed on the way to
   disk, not a second read). `FileNotFoundError` or `PermissionError` on
   open, or `OSError` mid-read: the partial destination file is unlinked,
   the path goes to `missing` (ENOENT) or `unreadable` (anything else),
   and the run continues. No `except OSError: pass`.
3. The snapshot contains exactly the files that were fully written and
   fsync'd. It does not contain a zero-byte placeholder for a missing
   file. The manifest's `missing` and `unreadable` arrays name what was
   left out, and `files` does not name them. The index entry copied from
   that manifest therefore does not promise a file the snapshot lacks.
4. If every configured source failed to scan at all (`NotADirectoryError`,
   source path gone), the run publishes nothing, exits `3`, and prints
   `no snapshot: <source> not a directory`. An empty but present source
   is a valid snapshot of an empty tree.
5. If at least one file was copied, or every source scanned clean and was
   simply empty, the snapshot is published. Exit `0` when `missing` and
   `unreadable` are both empty across all sources; exit `2` otherwise.
   Stdout lists each missing and unreadable path prefixed with the source
   name. The snapshot is still complete relative to its manifest: a
   restore that copies `files` gets every byte the manifest names.

A file that changes during the copy is not detected. The snapshot holds
whatever bytes `read` returned. That is a point-in-time copy of the bytes
the copier saw, not a freeze of the source. The design does not claim
filesystem-snapshot atomicity of the source (no `apfs` snapshot, no LVM).
The consistency claim is about the backup, not about the live tree: the
published snapshot's manifest and bytes match each other.

## 7. Retention

Policy: keep the newest `keep` published snapshots, `keep` from config,
default 14, minimum 1. `backupctl prune` and the tail of `backupctl run`
share one function.

Selection is `snaputil.list_snapshots` order (oldest first, name sort,
which matches the `snap-YYYYMMDD-HHMMSS-NN` shape) and the slice
`names[:len(names) - keep]` from `snaputil.prune_snapshots`
(`snaputil.py:33`). With `keep >= 1` and `len(names) >= 1` this never
includes the newest name. `backupctl` refuses to call prune when `keep < 1`,
which is the override of `prune_snapshots`'s `keep=0` behavior (verified:
it deletes every snapshot, contradicting its own docstring at
`snaputil.py:27`).

Deletion of each doomed name, still under the run lock:

1. `os.rename(snap-OLD, deleting-<pid>-<seq>-snap-OLD)`. After this,
   `list_snapshots` no longer returns it, so a restore that starts now
   will not pick it. A restore that already opened files inside it holds
   fds; POSIX leaves the inode alive until those fds close, and `rmtree`
   after the rename only unlinks directory entries. The reader finishes
   its copy or gets `ENOENT` on a path it has not opened yet — it does
   not observe a torn file that the writer is also writing, because
   nobody writes inside a published snapshot.
2. `shutil.rmtree` the `deleting-*` directory.
3. Drop that name from `index.json` via the atomic index write.

"Never leave the user without a usable snapshot" is the `keep >= 1` rule
plus "prune runs only after a successful publish on the `run` path". A
failed run does not prune. If only one snapshot exists, the slice is empty
and nothing is deleted. Prune does not delete the snapshot it just
published, because that name is the newest and the slice stops before it.

Disk growth: each published snapshot stores a full logical tree, but
unchanged files are hardlinked to the previous snapshot's inode
(section 8), so the bytes of an unchanged file are on disk once.
`snapshot_disk_usage` (`snaputil.py:39-51`) sums `st_size`, not allocated
blocks, so it reports logical size, not unique bytes. `backupctl list`
prints that number and labels it `logical_bytes`. Unique bytes are not
what that function measures; the design does not pretend they are.

## 8. Unchanged files

Granularity is **one regular file**, decided by `synccli.file_state`:
`size` (`st.st_size`) and `mtime` (`st.st_mtime`, float seconds).
`synccli.changed_files` (`synccli.py:36-42`) returns a path when it is
absent from the previous map or the `{size, mtime}` dict is not equal.

Previous map comes from the newest index entry for that source name, not
from a manifest inside the destination the way `synccli.sync` reads
`dst/.sync_manifest.json` (`synccli.py:75-79`). Override reason: the
incremental base is the last **published** snapshot, which may not be "the
destination", and the index is the cache of that snapshot's manifest.
There is one backup root and N sources; `sync` has one destination.

For each path `changed_files` does not return, and that is also not a
deletion:

- hardlink the previous snapshot's file into staging
  (`os.link(old, staging_path)`),
- copy the previous sha256 into the new manifest,
- do not read the file.

For each path it does return: copy bytes (section 6), compute sha256,
store `{size, mtime, sha256}`.

Hardlink failure (`EXDEV`, or the previous inode gone because a human
deleted the old snapshot) falls back to a full copy of that file. One
file, not the whole tree.

### 8.1 What this granularity misses

`file_state` is not a content hash. `changed_files` will treat a file as
unchanged, and `backupctl` will hardlink the old bytes, when:

- content changed but `st_size` and `st_mtime` did not (a write that
  restores mtime, `touch -r`, a copy that preserves both, a filesystem
  with 1-second mtime resolution where two writes land in the same
  second and the second write is what we miss — Darwin's `st_mtime` is
  float and is finer than 1 second, so the 1-second hole is not this
  host's, but the design still names it because `st_mtime` equality is
  the test `changed_files` actually performs at `synccli.py:40`);
- content changed and mtime moved backwards or was set equal by the
  writer;
- a file was replaced by another file of the same size with the mtime
  stamped to the old value.

It will treat a file as changed, and recopy, when only mtime moved
(chmod does not, but `touch` does) or size changed with identical bytes.
That direction wastes a copy; it does not store the wrong bytes.

Metadata other than size and mtime is not compared. Mode, owner, xattrs,
and symlink targets are out of scope: `scan_files` only records names
from `filenames` (`synccli.py:15-18`), so symlinks to files are copied as
the bytes `open()` returns (the link is followed), and symlinks to
directories are not walked as their own tree unless `os.walk` follows
them, which it does not by default. `backupctl` adopts that. A symlink is
backed up as the content it points at at copy time if `open` succeeds, and
as `unreadable` if it does not. The design does not claim to preserve
symlink-ness.

Sha256 is stored so a later audit can detect the mtime hole after the
fact. It is not consulted to decide "unchanged" on the steady-state path,
because that would re-read every file and erase the incremental saving.
An optional `backupctl run --verify` (not the scheduler's flag) re-hashes
hardlinked files and recopies on mismatch. Default run does not.

### 8.2 First run

No previous index entry for a source: every scanned file is "changed".
Full copy. This is the path section 9 budgets.

## 9. Performance budget — first full backup of ~1 GB

Target tree: 1 GiB, 20 000 files, 100 directories (200 files per
directory), 51 200 bytes each. That is "on the order of tens of thousands
of files" and ~1 GB. Measured on this machine (Darwin 27.2.0), this
volume (`/var/folders/.../T`), Python 3, the same `open`/`read`/`write`
pattern the copier in section 6 uses.

Measurement (script run against a tree built in `$TMPDIR`, then deleted):

| step | measured |
|---|---|
| `os.walk` + `os.stat` of 20 000 files, 1 024 000 000 bytes | 0.434 s |
| create that tree (write 20 000 × 51 200 B) | 3.240 s |
| copy that tree, 1 MiB chunks, `fsync` each file, 20 000 files | **5.571 s** |
| same copy, `read()` whole file, no fsync | 4.826 s |
| `json.dump` of 20 000 `{size, mtime}` entries + fsync | 0.039 s, 1 280 000 bytes |
| `os.link` × 2000, extrapolated to 20 000 | 6.88 s (not on the first-full path) |

`python3 -m unittest` (`test_synccli.py`): 6 tests, 0.006 s, all ok. Those
tests cover `scan_files` sort order, `collect_stale`, and `sync` writing
`.sync_manifest.json`. They do not cover a 1 GB tree; the 1 GB numbers
above are from a separate measurement, not from the unit tests.

Budget for the first full backup of one such tree, one source:

```
walk+stat     0.434 s
copy+fsync    5.571 s
manifest+idx  0.039 s   (upper bound; real manifest adds a 64-byte sha256 per file, ~1.3 MB extra JSON, same order)
publish rename ~0
--------------------
total         6.1 s
```

**Budget: 30 s.** That is about 5× the measured 6.1 s, set there so a
slower disk still fits. Derivation of the floor, not a guess: the copy
dominates, and the copy was measured at 5.571 s for 1 024 000 000 bytes
across 20 000 files with per-file fsync on this volume (~184 MB/s
effective, because per-file fsync and metadata updates dominate — a single
1 GiB sequential copy with one fsync on the same volume measured 0.262 s,
so the 5.571 s is file-count overhead, not media bandwidth). A rotational
disk or a network volume is outside this budget; the budget is for the
volume class just measured (local APFS, this host). If a run exceeds 30 s
on a tree of this size on this class of volume, that is a defect, not
expected behavior.

Sha256 of 1 GiB is included in the copy loop (hash the buffer already
read). It does not add a second pass. CPU cost of SHA-256 at this size is
under a second on any host that can fsync 20 000 files in 5.6 s; it is
covered by the 5× margin, not by a separate measurement.

N sources of this size, first run, are sequential under one lock:
`N × 6.1 s` measured floor, budget `N × 30 s`. Three directories today,
each ~1 GB: budget 90 s. A few dozen (take 40) of that size: budget
1 200 s. The scheduler interval must be longer than that or a second run
will see `busy` and exit 3, which is correct and is not a corrupt
snapshot.

## 10. Bounds

Notation: `N` configured directories. Source `i` has `F_i` files and
`B_i` bytes. `F = Σ F_i`, `B = Σ B_i`. `K` = `keep` (constant, default
14). `S` = number of published snapshots, `S ≤ K` after a successful
prune, `S` may be `K+1` for the moment between publish and prune.

| quantity | bound | stays flat? |
|---|---|---|
| per-run CPU/IO, first full | `O(F + B)` reads and writes. Measured 6.1 s at `F=20000`, `B=2^30` for `N=1` | no, linear in bytes copied |
| per-run CPU/IO, incremental, `C` files changed, `B_c` their bytes, `D` deletions | one `scan_files` + `file_state` per source = `O(F)` stats, then `O(C)` copies of `B_c` bytes, `O(F - C - D)` `os.link` calls, `O(D)` manifest bookkeeping. No read of unchanged bytes | the stat walk does not go flat as runs accumulate; it is flat in `S` (does not restat old snapshots) |
| memory | one manifest dict: measured 1.28 MB JSON for 20 000 `{size,mtime}` entries. In memory, budget `≤ 500 × F` bytes (path string + two numbers + sha256 hex). At `F = 20 000`, ≤ 10 MB. At `F = 10^6`, ≤ 500 MB. The copier holds one 1 MiB buffer, not the file. Override of `copy_file`'s `fsrc.read()` (`synccli.py:67`), which holds the whole file | flat in `N` except through `F`; flat in `S` (only the newest index entry is loaded, not all `K`) |
| index on disk | `≤ 500 × F × min(S, K)` bytes of JSON. At 20 000 files, 14 snapshots: `≤ 140 MB` | grows with `S` until `K`, then flat in time |
| backup-root unique bytes | `≤ B` for the first snapshot, plus `B_c` per later run, plus manifest overhead `≤ 500 × F × S`. Hardlinks share inodes. Logical size reported by `snapshot_disk_usage` is `≤ S × B`, which over-counts shared inodes | unique bytes flat in `S` for the unchanged subset; logical size is not |
| lock / scratch | 1 lock file, 1 staging dir, 1 index tmp. Independent of `N`, `F`, `S` | flat: exactly 1 of each during a run, 0 staging after |
| prune work | `≤ S - K` renames + `rmtree`, and `S ≤ K+1` after the previous successful run, so at most one snapshot deleted per run unless recovery finds a backlog. `rmtree` cost is `O(F_old)` unlink calls, not `O(B)` of IO, because hardlinked data blocks are freed only when the last link goes | one snapshot per run in steady state |

`N` itself scales the stat walks and the manifest keys, not the lock, not
the publication protocol, not the index write count (still one atomic
replace per run). Going from 3 directories to 40 multiplies `F` and `B`
by however large those directories are; it does not multiply the number
of locks (bound: 1) or the number of index writes (bound: 1 per run,
plus 1 if recovery rewrites before the run).

## 11. Run procedure (the contract in order)

1. Load config. Reject `keep < 1`, duplicate source names, names that are
   not a single safe segment, missing `backup_root`.
2. `flock` exclusive non-blocking. Fail exit 3 if held.
3. Reap `staging-*`, `deleting-*`, `index.json.tmp-*`.
4. Load or re-derive `index.json` (section 5.2).
5. Allocate `staging-<pid>-<seq>`. Record `st_dev`; abort if it differs
   from `backup_root`.
6. For each source, in config order: `scan_files`, `file_state`,
   `changed_files` against the newest index entry, copy or hardlink
   (sections 6 and 8). Record `missing` / `unreadable`.
7. Write `.snapshot_manifest.json` in staging, fsync file, fsync staging
   directory fd.
8. `os.rename` staging onto `snap-YYYYMMDD-HHMMSS-NN`. fsync `backup_root`
   directory fd. The snapshot is now published. A crash after this is
   recovery case "rename done".
9. Atomic-replace `index.json` with the new entry appended.
10. Prune (section 7) only if step 8 happened.
11. Print one line: snapshot name, files copied, files hardlinked, missing
    count, unreadable count. Exit 0 or 2.

Restore is not a `backupctl` subcommand in this design. It is specified
so the reader contract is testable: pick a name from
`snaputil.list_snapshots`, read `.snapshot_manifest.json`, copy each
`files` entry out through `confine`, refuse to copy a path not in
`files`. A restore never writes into `backup_root`.

## 12. Overrides, listed once

1. **`synccli.sync` (`synccli.py:72-87`) is not called.** Truncating
   manifest write, no staging, swallowed copy errors, single destination.
2. **`synccli.copy_file` body (`synccli.py:65-69`) is not called.**
   Whole-file read, `except OSError: pass`. Parent creation at line 64
   is the pattern the new copier repeats (`os.makedirs(..., exist_ok=True)`).
3. **`snaputil.safe_snapshot_path` (`snaputil.py:54-63`) is not called.**
   Does not confine `..` or absolute segments. Verified.
4. **`snaputil.prune_snapshots` (`snaputil.py:23-36`) is not called.**
   Its selection slice is reused; its `shutil.rmtree` is not, and `keep < 1`
   is rejected because `keep=0` deletes the newest snapshot. Verified.
5. **`snaputil.is_stale` (`snaputil.py:66-73`) is not called.** Body
   disagrees with its docstring at equality. Retention is name-order, not
   mtime.
6. **`synccli.collect_stale` (`synccli.py:45-59`) is not called.** No
   fresh-flag in this design.
7. **Change detection base is the published index, not
   `dst/.sync_manifest.json` as `sync` loads it (`synccli.py:75-79`).**
   `changed_files` and `file_state` are still the comparison.
8. **Manifest write is temp-file + fsync + rename, not
   `open(..., "w")` + `json.dump` (`synccli.py:85-86`).**
