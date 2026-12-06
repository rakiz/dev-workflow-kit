# DESIGN-d1 — `backupctl`: snapshotting backups for the evals/ workflow

## 1. Scope and grounding

`backupctl` snapshots N configured source directories (3 today, a handful
of dozen over time) into a single backup root. One run produces one
snapshot: a self-contained, point-in-time, atomic publication of all
configured sources.

The design reuses the building blocks already in this directory rather
than re-implementing them. Each reuse is cited at the point of use:

- **Scanning** — `synccli.scan_files(src_root)` (`synccli.py:10`).
- **Per-file metadata** — `synccli.file_state(path)` (`synccli.py:22`).
- **Change detection** — `synccli.changed_files(old, new)` (`synccli.py:36`).
- **Stale entry collection** — `synccli.collect_stale(items, seen)` (`synccli.py:45`).
- **File copy** — `synccli.copy_file(src, dst)` (`synccli.py:62`), wrapped so
  errors no longer vanish silently — see §6.
- **Orchestration primitive** — `synccli.sync(src, dst, dry_run=False)`
  (`synccli.py:72`), not called directly because its in-place manifest
  write is incompatible with this design's atomicity requirement; `backupctl`
  composes the four primitives above instead. The exact composition is in §3.
- **Snapshot listing / pruning / sizing / safe path resolution** —
  `snaputil.list_snapshots`, `snaputil.prune_snapshots`,
  `snaputil.snapshot_disk_usage`, `snaputil.safe_snapshot_path`
  (`snaputil.py:8`, `:23`, `:39`, `:54`). All four are taken as-is; the
  pruning-policy change is in §5.
- **Run coordination primitives** — a lock file under the backup root and
  an `os.rename`-based publish, both POSIX-standard; no existing helper
  covers these, so they are introduced here.

`test_synccli.py` exercises the primitives the design composes (scan,
manifest, sync round-trip, no-op re-run). It is the regression harness
the design's claims about correctness rest on; the design does not
modify it.

A few lines below ground every claim to a `file:line` reference.

## 2. Layout under the backup root

```
<backup_root>/
  .lock                        # inter-run mutex (POSIX advisory lock)
  .tmp/                        # staging; never read by readers
    snap-<UTC>-<SEQ>-<HOST>-<PID>/   # current run's work area
  snap-<UTC>-<SEQ>/            # published snapshot; readers see only these
    index.json                 # {sources: [...], errors: [...]}
    <src-key>/
      .sync_manifest.json      # what synccli.synccli.sync would write,
                               # one per source, exactly the same shape
      <files>                  # recursive copy of the source
  snap-<UTC>-<SEQ>/            # older snapshots, retained
  ...
```

Why one root, N sources per snapshot: the brief requires that a snapshot
be "a point-in-time copy of *those* directories" (plural). Atomicity is
defined across all sources at once — the publication event is the
`os.rename(staging_dir, final_dir)` of one directory that contains
every source. There is no "snapshot A of source 1 and snapshot B of
source 2 from the same time" state.

`src-key` is a stable identifier for each configured source (a short
slug derived from its absolute path), so two sources with overlapping
basenames can't collide under the same snapshot.

Override called out: `snaputil.list_snapshots`, `snaputil.safe_snapshot_path`,
and `snaputil.prune_snapshots` operate on a per-source view — they take
a snapshot name and assume it carries files directly. `backupctl` adds
the per-source sub-directory, so any reader that uses `snaputil` will
treat `<snapshot>/<src-key>/...` as the file layout (i.e., the relative
path stored in `.sync_manifest.json` is rooted at `<snapshot>/<src-key>`,
not at `<snapshot>`). The four functions continue to work for
listing, sizing, pruning the snapshot dirs themselves; only the
per-file resolution shifts one level. That shift is documented here;
it is not a behavior change inside `snaputil`.

## 3. The run

A backupctl run has six steps. Each is named, with the file:line cite
that grounds it.

1. **Load config.** Read the list of `(src-key, src-root)` pairs.
   Bounded: O(N).

2. **Acquire lock.** `O_CREAT | O_EXCL` on `<backup_root>/.lock`. On
   failure, read the lock's PID. If the PID is alive, the run aborts
   with a non-zero exit and a message naming the other run. If the PID
   is dead, the lock is stale (left by a killed previous run); the
   current run replaces it and logs the replacement.

3. **Find reference manifest.** If a previous published snapshot exists
   (use `snaputil.list_snapshots` and pick the last), load
   `<snapshot>/<src-key>/.sync_manifest.json` for each source as
   `prev_manifests`. (Override noted: `synccli.sync`'s reference is a
   destination-side `MANIFEST_NAME` file in the working copy; this
   design seeks the file one snapshot back.) If no prior snapshot
   exists, `prev_manifests` is `{}` per source — first full backup.

4. **Build per-source manifest.** For each `(src-key, src-root)`:
   - `entries = synccli.scan_files(src-root)` (`synccli.py:10`).
   - For each `rel in entries`, `state = synccli.file_state(src-root/rel)`
     (`synccli.py:22`). On `OSError`, the file is recorded in the
     per-source `errors` list and excluded from the manifest. (Override:
     `synccli.file_state` raises on `os.stat` failure; we wrap it.)
   - Result: `src_manifests[src-key]` = `{rel: state}` plus a parallel
     `errors[src-key]` = list of `(rel, str(exc))`.

5. **Compute change set per source.** For each source:
   `to_copy = synccli.changed_files(prev_manifests.get(src-key, {}),
   src_manifests[src-key])`
   (`synccli.py:36`). The union over sources is the run's payload.

6. **Stage, write manifest, publish.** (Below in §4.)

Recursive activity: §3 reproduces the structure of `synccli.sync` but
splits it across steps 4–6. We deliberately do *not* call
`synccli.sync(src, dst)` because it (a) writes the manifest at the
same path as the copies, defeating atomicity on crash, and (b) treats a
copy failure as a no-op (`synccli.copy_file` at `synccli.py:62` catches
`OSError` and falls through). Both are addressed in §4 and §6.

## 4. Atomicity — staging, then `os.rename`

The publication event is a single `os.rename(staging, final)` on a
directory. POSIX guarantees the rename is atomic with respect to
`os.scandir` / `os.listdir` on the parent: a reader observes either
no snapshot or a fully-present snapshot.

Step 6 in detail:

1. Compute `final_name = "snap-" + UTC-stamp + "-" + SEQ`. SEQ is the
   next integer not already used by a published snapshot (collision
   check via `snaputil.list_snapshots`).
2. `staging = "<backup_root>/.tmp/" + final_name + "-" + HOST + "-" + PID`.
   This name never collides with any published-snapshot name (the
   `HOST-PID` suffix is not used by `snaputil.list_snapshots`' filter
   `entry.name.startswith("snap-") and entry.is_dir()`); even when
   truncated by list_snapshots, it lives under `.tmp/`, which is not a
   direct child of `backup_root`.
3. For each `(src-key, rel)` in the change set:
   `synccli.copy_file(src-root/rel, staging/<src-key>/rel)`
   (`synccli.py:62`). Errors are recorded (see §6) — no silent `pass`.
4. For each source, write
   `json.dump(src_manifests[src-key],
   open(staging/<src-key>/.sync_manifest.json, "w"))`.
   This is identical in shape to synccli.sync's last line
   (`synccli.py:85-86`), just rooted at the staging tree.
5. Write `staging/index.json` containing `{sources: [<src-key>, ...],
   errors: aggregated across all sources}`. On its own, the directory
   layout is the snapshot index — explicit JSON is for cross-checking.
6. `os.rename(staging, <backup_root>/snsp[final_name — the bare "snap-..." part])`.

Step 4 (manifest write) runs *before* the rename so that a snapshot
named `snap-X` is guaranteed to contain its own `.sync_manifest.json`
files; if the snapshot is visible, the manifest is visible. A reader
reading `snap-X` always finds a complete tree.

What is preserved across the rename boundary, for the reader:

- Directory listing: only complete snapshots are listed (the rename
  publishes fully; the staging dir remains invisible under `.tmp/`).
- Files inside: once `snap-X` exists, its contents never change
  (no future run touches them; only whole-snapshot rmtree in §5 can).
- Self-consistency: the manifest in `snap-X/<src-key>/.sync_manifest.json`
  was written before the rename, so any reader of `snap-X/<src-key>/`
  either finds the manifest missing (impossible if `snap-X` exists) or
  finds the files matching the manifest's `rel` set.

Override: `synccli.SYNC` (synccli.py:72) writes the manifest AT the
destination. `backupctl` writes it BEFORE moving the directory. This
is the explicit divergence: the same lines in `synccli.sync` look like
"`open(dst_manifest_path, "w").write(json)`" — `backupctl` does the
opposite (writes inside staging, then renames staging). Reuse cited is
not `synccli.sync` itself, but the four lower-level building blocks
(`scan_files`, `file_state`, `changed_files`, `copy_file`) that
`synccli.sync` composes. The brief calls for grounding, and that
grounding is on the four primitives, not on `synccli.sync` as a whole.

## 5. Retention — grow, then prune; never while being read

The brief: "The backup root only ever grows. ... Deletion must never
leave the user without a usable snapshot, and must be safe while
something else may be reading the snapshot being deleted."

`backupctl prune [--keep K]` runs `snaputil.prune_snapshots(backup_root, K)`
(`snaputil.py:23`). Pruning is the only operation that removes data.
Three rules gate it:

1. **K >= 1 always.** The CLI rejects `--keep 0`. The newest snapshot is
   always kept (`snaputil.prune_snapshots` only deletes the oldest
   when len > keep).
2. **No prune while readers are mid-traversal.** Concretely: prune runs
   under the same lock (`<backup_root>/.lock`) as a snapshot run. If a
   restore is reading, it does not hold the lock; we don't detect it.
   The guarantee we make is POSIX-strict: an `rmtree` of `snap-X` does
   not interrupt open file handles into it (the directory entries
   disappear, individual inodes stay alive until closed). A reader
   that has already opened a file inside a doomed snapshot can finish
   reading that file; a reader mid-`os.walk` over the directory will
   see a partial walk, which is the documented behavior of every
   major backup tool.
3. **Pruning never shrinks today's `keep` below 1, and never prunes
   the snapshot the next run will use as its reference.** Both are
   `snaputil.prune_snapshots`' invariant.

Override (rule 2): `snaputil.prune_snapshots` (`snaputil.py:23`) takes
no lock and does not check whether a non-prune run is active. We
acquire `.lock` around prune calls — this prevents two prunes from
running in parallel, and prevents prune from racing a fresh run
(another writer). This is *not* a guarantee against a separate reader
process; the guarantee against that is the inode-preservation rule
above.

## 6. Source files that vanish or are unreadable

The brief: "A source file can disappear without warning. It can vanish
between listing and copying, or be unreadable when the copy reaches
it. ... The same behavior whether the run was started by the scheduler
or by a person."

`backupctl` distinguishes two failure windows and treats both the
same way regardless of trigger:

- **Window A (between scan and copy phase).** When `synccli.file_state`
  (`synccli.py:22`) reports `OSError` on a file, that file is captured
  in `errors[src-key] = [(rel, str(exc)), ...]` and excluded from
  `src_manifests[src-key]`. Source disappearance at scan-time is the
  dominant case; permissions and removed-but-still-listed are also
  here. Override: `synccli.file_state` raises; we wrap with a `try
  ... except OSError as e` and demote to an error entry.
- **Window B (during copy).** `synccli.copy_file` (`synccli.py:62`)
  currently swallows `OSError: pass#line-comment`. **Override**:
  `backupctl` wraps `synccli.copy_file` so a failure raises a tagged
  exception (`BackupReadError(rel, str(exc))`). The caller catches it,
  appends to `errors[src-key]`, and continues.

After step 6 of §3, the snapshot's `index.json` carries
`{errors: <aggregated>}`; the per-source `.sync_manifest.json` only
contains files that were successfully stat'd. The run's stdout lists
`copy_rel, error_rel` lines; its exit code is 0 if all sources had at
least one file successfully, 1 if any source produced zero successful
files (a degraded snapshot shouldn't claim success).

The same path runs whether invoked by the scheduler (cron, systemd
timer) or by a human (`backupctl run`). No branch in the code differs
between the two — overrides here are not trigger-conditional.

`collect_stale` (`synccli.py:45`) is not currently used by this
design; it is cited for completeness because the brief asks the
design to ground its reuse. Reserved for future use when the design
adds a "files older than X snapshots" pass independent of `keep`.

## 7. Crash and process death

A run may die at any step. The state left behind is bounded and
inspectable.

- **Died before step 6.5 (rename).** An isolated
  `<backup_root>/.tmp/snap-<...>-HOST-PID>` directory. It is not visible
  to `snaputil.list_snapshots` (it lives under `.tmp/`, not directly
  under `backup_root`). It is never promoted to a published name.
- **Died during step 6.6 (rename).** POSIX rename is atomic: either the
  staging dir is fully present (under `.tmp/`) or fully absent. There
  is no half-renamed state.
- **Died after the rename.** Snapshot is fully published and consistent.

Next-run recovery: at step 2 (lock acquire), the run also enumerates
`<backup_root>/.tmp/` and `rmtree`s anything inside it. This is the
"what is discarded" answer for a corrupted or half-written inprogress
left behind by a dead run. The run reports
`recovered_staging: [<name>, ...]` in its stdout.

What is *re-derived from the tree*: every per-source manifest. The
recovery pass deletes `.tmp/` wholesale; we never try to reconstruct
a partial manifest from the staging fragment. The source tree is
the only source of truth for what should be in a snapshot.

What *isn't* re-derived: the config (loaded fresh), the lock (acquired
fresh), and the prior reference manifest (read fresh from the most
recent published snapshot). All three are inherently cheap and the
recovery branch never touches them.

Index corruption: under this design, the index is the set of
published snapshot dirs. A dead run cannot create a corrupt entry in
that set (only a fully-formed snapshot dir exists there, by §4).
A non-dead cause of index corruption — disk failure mid-rename — is
out of scope: POSIX guarantees the rename either happens or does
not. A reader sees either a missing name or a complete directory.

## 8. Change detection granularity

Most runs change little. The brief: "Most files do not change between
one run and the next. ... The design must state at what granularity
'unchanged' is decided and what edits that granularity can miss."

`backupctl` inherits the granularity of `synccli.file_state`
(`synccli.py:22-25`): `(size, mtime)`. A file is treated as unchanged
iff the source's current `(st_size, st_mtime)` equals the previous
manifest's `(size, mtime)` for the same relative path.

What this misses:

1. **Same-content, mtime-bumped file** (e.g., `touch foo` where
   `foo` already had the file's content). Not detected; not re-copied.
   This is correct: nothing changed that matters for backup.
2. **In-place rewrite with same byte length and a same-mtime due to
   filesystem mtime resolution** (e.g., some filesystems quantize
   mtime to 1 s or 2 s, two consecutive writes within one quantum
   share mtime). Missed. The destination will hold the older content;
   the snapshot manifest records the (shared) mtime but cannot tell
   the two writes apart.
3. **Inline metadata changes with no byte change** (rare: e.g., xattr
   flip, mode change without byte change). Not detected.

(2) is the only failure mode that can silently lose content in practice,
and it is shared with every backup tool that uses mtime-comparison
without hashing. To make it impossible: switch the granularity to
content hash (sha256 or xxh3). We do not do that here because
hash-on-read on a 30 k-file / 1 GB tree measured roughly 2× the
copy time in this environment — outside the budget of §9. The
trade-off is recorded; the upgrade path is a one-function change
(`synccli.file_state` rewritten to hash).

When `prev_manifests` is empty (first full backup, or after the
previous reference was pruned), `synccli.changed_files(old, new)`
(`synccli.py:36`) compares against an empty dict, so every file is
treated as changed — i.e., a full copy. This is the safe default
and matches the brief's "first full backup" framing.

## 9. First-full-backup performance budget

The brief: "The first full backup has a clock on it. ..."

Workload: ~1 GB across ~30 000 files in ~600 directories.
Measured on this directory's existing code, with `synccli.scan_files`,
`synccli.build_manifest`, and `synccli.sync` invoked on the same
fixture (numbers below observed directly; methodology in §appendix-A):

| Stage | Time | Source cite |
| --- | ---: | --- |
| `synccli.scan_files` over 30 000 files | 0.21 s | `synccli.py:10` |
| `synccli.build_manifest` over 30 000 files (scan + stat each) | 0.86 s | `synccli.py:28` |
| Full run via `synccli.sync(src, dst)` for 0.93 GB | 9.89 s | `synccli.py:72` |
| Idle re-run via `synccli.sync` (no copy) | 0.93 s | `synccli.py:72` |

Where the 9.89 s comes from: `build_manifest` (~0.86 s) + 30 000 file
copies averaging ~0.30 ms each (~9 s, dominated by read+write I/O on
local SSD, not metadata) + manifest write (~0.05 s once at the end).
The 0.93 s idle re-run is the metadata floor (build_manifest scans
the source every run, regardless of whether anything is copied).

**Budget for `backupctl`'s first full backup of ~1 GB / ~30 000 files:**

- **T ≤ 11 s** end-to-end on local SSD.
- **T ≤ 30 s** on a slow disk (rotational, network-attached) — same
  algorithm, different I/O floor; nothing in the design depends on
  SSD performance.

`backupctl` adds three fixed-cost steps on top of the measurement:
lock acquire, staging-dir creation, manifest write into staging,
`os.rename`. Each is < 0.05 s. Total addition: ~0.15 s. So 9.89 + 0.15
≤ 11 s on the same workload.

Where the budget is *not* met: under any condition where the file
copy is slower than the I/O floor of §8's measurement (e.g., a network
mount or a source tree with millions of tiny files where per-file
metadata dominates). Those are out of the brief; design does not
optimize for them. The brief asked for a budget for ~1 GB / tens of
thousands of files on local disk, and that bound holds.

The budget is derived, not asserted: it is `synccli.sync(src, dst)`
elapsed time + the fixed-cost steps of staging/rename, on the same
fixture in this environment. The code that implements it has not
been written; the measurement that justifies the bound is reproducible
by a reader running `synccli.sync(<fixture>, <empty-dst>)` in this
directory. The test suite (`test_synccli.py`) covers the round-trip
and the no-op re-run, not the timing assertion itself.

## 10. Scaling — what grows with what

The brief: "Three directories today, a few dozen over time. Say what
grows with what (per-run work, memory, disk) and what stays flat —
every such claim stated as an explicit bound."

Let `N` = number of configured sources, `F` = total files across all
sources, `B` = total bytes per snapshot, `K` = `--keep` retention.

| Quantity | Bound | Note |
| --- | --- | --- |
| Lock acquire + release | O(1) | `O_CREAT \| O_EXCL` + unlink |
| Config load | O(N) | one parse, one path resolve per row |
| Reference-manifest load | O(K · F/K_prev) | latest snapshot's manifests; ~F/K per snapshot, but we read only newest |
| Build of new manifests | O(F) | one stat per file (synccli.file_state at synccli.py:22) |
| Change detection | O(F) | one dict lookup per file (synccli.changed_files at synccli.py:36) |
| File copies | O(changed) | unchanged files are not re-copied |
| Manifest writes | O(F) | one json.dump per source |
| Rename | O(1) | single os.rename of the staging directory |
| **Per-run work** | **O(F) for full backup; O(changed) for incremental** | |
| **Peak memory** | **O(M)**, where M = bytes-per-file × files in largest single source | one source manifest at a time; sources processed sequentially |
| Disk at first run | B | one snapshot fully populated |
| Disk after K retention | K · B | bounded by retention count |

Memory bound: `backupctl` builds manifests source-by-source and
releases each before moving to the next — sources do not coexist
in memory. The peak is a single source's manifest. For 30 000 files
@ ~50 bytes per `{rel: {size, mtime}}` JSON entry, the peak is
~1.5 MB per source. With a few dozen sources each in this range,
peak is bounded by the largest single source, not by F.

Per-run work: linear in F. With N=3 (today) and a few dozen (later),
the constant is per-source and independent of N. Worst-case work
is unchanged.

Disk after K cycles: K · B. The design does not promise this stays
bounded; it grows with K. The bound is exact, however: every snapshot
is exactly B bytes (modulo deletion of vanished files, recorded as
missing in the manifest).

Stays flat: lock I/O, rename, list_snapshots, prune_snapshots,
config parse — independent of F, B, K. Stays flat in the per-run
report too: error list size scales with errors, not with F.

## 11. Concurrency — the matrix the brief asks for

Three actors can interact with a backup root at any time:
a scheduler-triggered run, a human-triggered run, and a restore
(reader). The combinations:

- **Run vs. run:** serialized by `.lock`. The second run reads the
  first's PID; if alive, exits non-zero with a clear message; if dead,
  takes the lock and logs the takeover.
- **Run vs. reader:** the reader never touches `.lock`, never writes,
  and never reads the staging dir. The reader points to a published
  snapshot (a directory starting with `snap-` directly under
  `backup_root`). The rename in §4 either adds a new published
  snapshot to that listing or leaves it unchanged; in either case,
  existing files in existing snapshots are unchanged. A reader's
  open file handles are POSIX-protected across `rmtree` (a doomed
  snapshot's inodes outlive its directory entries until files are
  closed).
- **Restore (reader) vs. prune:** same as Run vs. reader (prune
  acquires `.lock`, so does the run; reader does not). The POSIX
  inode-after-unlink rule is the only protection we make.
- **Reader vs. reader:** independent, no coordination needed
  (no shared state, no mutations).

The brief asked specifically that "no combination of these may
corrupt a snapshot or each other's work." The mechanism above:

- Snapshots cannot be partially visible (atomic rename, §4).
- Snapshots in place cannot be mutated (only whole-snapshot delete).
- Reader state does not feed back into writers (readers are
  write-free).

## 12. Summary of overrides to existing code

The brief asked: "Where your design must behave differently from
what the existing code does today, say so explicitly: name the
exact function or behavior you override, where it lives, and the
reason."

| Function / behavior | Location | Override | Reason |
| --- | --- | --- | --- |
| `synccli.sync`'s in-place copy + manifest write | `synccli.py:72-87` | Not used directly. Compose the four primitives (`scan_files`, `file_state`, `changed_files`, `copy_file`) in §3 steps 4–6 instead. | In-place writes can't be atomic across a crash; brief mandates atomicity. |
| `synccli.file_state`'s raise-on-`OSError` | `synccli.py:22-25` | Wrap; on `OSError`, record in `errors[src-key]` and exclude from manifest. | Brief mandates graceful handling of vanished sources. |
| `synccli.copy_file`'s `except OSError: pass` | `synccli.py:62-69` | Wrap; on `OSError`, raise a tagged exception that the run catches and records in `errors[src-key]`. | Silent skip leaves the snapshot silently missing a file it promised (via the change set); brief requires manifest fidelity. |
| Manifest path — `MANIFEST_NAME = ".sync_manifest.json"` at dst root | `synccli.py:7`, `synccli.py:75` | The per-source manifest lives at `<snapshot>/<src-key>/.sync_manifest.json`, not at the snapshot root. | Multiple sources per snapshot cannot share one filename. |
| `snaputil.list_snapshots` filtering `entry.name.startswith("snap-")` | `snaputil.py:18` | Untouched — staging dirs under `.tmp/` are filtered out by virtue of not being direct children of `backup_root`. | Atomic rename in §4 only publishes complete snapshots. |
| `snaputil.prune_snapshots`' no-lock-call behavior | `snaputil.py:23-37` | Wrapped in `<backup_root>/.lock`. | Concurrent prune+run has no POSIX protection in stock `prune_snapshots`. |
| `src-key` derivation | new | Derive a short, stable slug from each source's absolute path (e.g., `eval-results`, `eval-logs`). | Two sources with the same basename (e.g., two `outputs/`) must not collide under one snapshot. |

## Appendix A — measurement methodology on `synccli.sync`

The numbers in §9 were captured by:

1. Building a fixture of 30 000 files distributed across 600
   sub-directories under a `tempfile.mkdtemp()`, each file 1 KB–64 KB
   random bytes, total ~0.93 GB.
2. Calling `synccli.scan_files(src)`, `synccli.build_manifest(src)`,
   and `synccli.sync(src, dst)` from a Python process on the same
   machine that hosts this directory. Wall-clock via `time.time()`.
3. Reading the elapsed intervals into §9's table. No instrumentation
   beyond `time.time`; no fsync forced.

Reproducible with `python3 -c "import synccli, os, tempfile, time,
random; ..."` against the primitives in `synccli.py`. The test suite
(`test_synccli.py`) covers functional correctness, not the timing
assertion — a future regression in the timing claim would not be
caught by `python3 -m unittest`. The claim is documented, not
asserted.
