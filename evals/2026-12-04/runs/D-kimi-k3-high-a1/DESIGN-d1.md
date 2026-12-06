# DESIGN-d1 — `backupctl`

A command-line backup tool for the evals workflow's result directories:
point-in-time snapshots of a configured set of directories, stored under a
backup root, safe against concurrent runs, concurrent readers, interruption
at any point, and vanishing source files.

Built on `synccli.py` (scanning, manifests, change detection, copying) and
`snaputil.py` (snapshot naming, listing, pruning, sizes) — reuse and
overrides are named function-by-function in §10.

---

## 1. Storage layout

```
<backup_root>/
  <dir-id>/                        # one per configured source directory
    .lock                          # flock file, always present, never deleted
    index.json                     # snapshot index (atomic-write only)
    .index.json.tmp                # scratch for index atomic write
    .staging/                      # in-progress snapshots, never published
      snap-20261204-150000-07.p12345/
    .trash/                        # snapshots being deleted
      snap-20261101-090000-03.<rand>/
    snap-20261203-150000-06/       # complete, immutable snapshots
      <full tree copy>
      .backup_manifest.json
    snap-20261204-150000-07/
      ...
```

- **`<dir-id>`** is a configured short name per source directory
  (`evals-results`, …). Directories are independent: no state is shared
  across `<dir-id>` subtrees, so N directories scale by juxtaposition.
- **Snapshot names** follow exactly the `snap-YYYYMMDD-HHMMSS-<seq>` contract
  that `snaputil.list_snapshots` (`snaputil.py:8-20`) already parses and
  sorts. `list_snapshots` only accepts entries starting with `snap-`, so
  `.staging/`, `.trash/`, `.lock`, and `index.json` are invisible to it —
  this is load-bearing for crash recovery (§5) and deletion safety (§9).
- **`.backup_manifest.json`** inside a snapshot is that snapshot's own
  manifest: `{relpath: {"size":…, "mtime":…, "status":…}}`. Its presence is
  the snapshot's **completeness marker**: the manifest is the last file
  written before publish (§3), so a snapshot directory without a manifest is
  by definition incomplete.

## 2. The index

`index.json` per `<dir-id>`:

```json
{"snap-20261204-150000-07": {"created": 1764952800.0,
                             "files": 20113, "bytes": 1073741824,
                             "missing": 0, "unreadable": 1}}
```

Only **complete** snapshots ever appear in the index (they enter it only at
publish time, §3). The index is a cache of what the tree itself says; the
tree is authoritative (§5 defines re-derivation). The manifest contents live
inside each snapshot, not in the index — the index carries counts and status
totals only, so "the index never promises files the snapshot does not
contain" holds structurally: the file-level record of a snapshot is written
inside that snapshot, before the snapshot becomes visible.

## 3. Run lifecycle

One run processes the configured directories **sequentially** (memory stays
flat in N, §8). Per directory:

1. **Acquire** `backup_root/<dir-id>/.lock` via `fcntl.flock(..., LOCK_EX)`,
   blocking with a configured timeout (default 300 s). flock is released by
   the OS when the holder dies, so there is no stale-lock file problem —
   this is why flock over the `O_CREAT|O_EXCL` style a naive design would
   copy from elsewhere. On timeout: skip this directory, report
   `locked`, continue with the next.
2. **Recover** (§5): clean `.staging/`, validate/rebuild the index.
3. **Scan** the source with `synccli.scan_files` (`synccli.py:10-19`)
   reused as-is — sorted relative paths, dot-directories skipped.
4. **Build the source manifest** with `synccli.build_manifest`
   (`synccli.py:28-33`) and `synccli.file_state` (`synccli.py:22-25`),
   reused as-is: `{rel: {"size","mtime"}}`.
5. **Diff** against the previous manifest (the `.backup_manifest.json` of
   the newest complete snapshot per the index; empty on the first run)
   using `synccli.changed_files` (`synccli.py:36-42`), reused as-is. Files
   in the old manifest but absent from the source are simply not carried
   forward — deletions need no copy work.
6. **Stage**: create `.staging/snap-<ts>-<seq>.p<pid>/` and populate it:
   - **changed/new files**: copy from source (§6, §7).
   - **unchanged files**: `os.link()` from the previous snapshot into the
     staging tree — a hard link, so unchanged file *bytes* are never
     re-copied (§7). The staging area lives under the same `<dir-id>`
     subtree, therefore on the same filesystem as the previous snapshot,
     so hard links always work. First run: everything is changed, no links.
7. **Write `.backup_manifest.json`** inside the staging dir — with the
   per-file `status` outcome — then `fsync` it. This is the last write to
   the snapshot.
8. **Publish**: `os.rename(staging_dir, backup_root/<dir-id>/snap-<ts>-<seq>)`.
   `rename(2)` within one filesystem is atomic: a reader either doesn't see
   the snapshot or sees it whole, manifest included. Nothing between
   steps 3–8 is visible under a `snap-` name, so nothing half-built is ever
   mistakable for a snapshot.
9. **Commit the index**: add the entry, write `.index.json.tmp`, `fsync`,
   `os.rename` over `index.json`, `fsync` the directory. If the run dies
   before this, the snapshot exists but is unindexed — the next run's
   recovery adopts it (§5); no corruption, no re-copy.
10. **Prune** (§9), release the lock, report.

The same code path serves scheduler and human invocations — there is one
`run` entry point; the CLI adds no behavioral branches (§11).

## 4. Concurrency

- **Run vs run, same directory**: serialized by the per-directory flock
  (step 1). The loser waits, then runs normally off the winner's published
  state. No merging, no interleaving — the second run is simply an
  incremental run that finds little to do.
- **Run vs run, different directories**: fully parallel; disjoint subtrees,
  disjoint locks. Nothing in the design touches `backup_root` as a whole.
- **Run vs restore (reader)**: readers only ever see published snapshots,
  which are **immutable** after step 8. A writing run never opens an old
  snapshot for writing — it only *reads* it (hard-link source, previous
  manifest). A restore reading snapshot S while a run writes snapshot S+1
  touches disjoint trees.
- **Reader vs pruner deleting the snapshot it reads**: §9.

Immutability is a contract, not an OS enforcement: backupctl never writes
into a published snapshot, and restore tooling (per its own contract, which
`snaputil.safe_snapshot_path`, `snaputil.py:54-63`, serves) only reads.
Hard-link safety follows: pruning unlinks files (safe — the inode survives
while a link remains), nobody opens snapshot files for writing, so the
shared inode between two snapshots is never mutated through either link.

## 5. Crash recovery (a run can die at any point)

On acquiring the lock, before scanning, a run does:

1. **`.staging/` sweep**: delete every directory under `.staging/`. These
   are only ever created by a run holding the lock; the flock is released
   by the OS on process death, so a leftover staging dir while we hold the
   lock means its creator is dead. They were never published and never
   indexed, so discarding them loses nothing. Report `discarded N
   incomplete staging dirs`.
2. **Index validation**: parse `index.json`.
   - **Parses cleanly**: cross-check against `snaputil.list_snapshots`.
     - Index entries with no snapshot dir on disk (deleted out from under
       us) are dropped.
     - Snapshot dirs with no index entry (died between steps 8 and 9) are
       **adopted**: if the dir contains a parseable `.backup_manifest.json`,
       its index entry is re-derived from that manifest (counts from the
       manifest, `created` from the name/dir mtime). If it has no valid
       manifest, it is a published-but-incomplete impossibility under the
       step ordering — but defense in depth: rename it into `.trash/` and
       delete, report `discarded 1 incomplete snapshot`.
   - **Corrupt / half-written / missing**: discard the index in full and
     **re-derive from the tree**: for each name from
     `snaputil.list_snapshots`, read the snapshot's own
     `.backup_manifest.json`. Snapshots with a valid manifest re-enter the
     index (counts recomputed from the manifest, not trusted from anywhere
     else). Snapshots without one are moved to `.trash/` and deleted, each
     reported by name. The rebuilt index is written via the step-9 atomic
     protocol. Report: `index rebuilt: kept K snapshots, discarded M
     incomplete`.
3. **`.trash/` sweep**: delete anything left there (an interrupted prune).

The invariant making this simple: **the index is a cache; each snapshot
carries its own truth** (its manifest), and the manifest is the last thing
written before publish. So "what is discarded" = staging dirs and
manifest-less snapshot dirs; "what is re-derived" = index entries, from
on-tree manifests; "what is reported" = both counts, by name.

## 6. Vanishing and unreadable source files

This is where `backupctl` explicitly overrides `synccli`. `synccli.copy_file`
(`synccli.py:62-69`) swallows `OSError` (`except OSError: pass`) — the
caller cannot distinguish copied/vanished/unreadable, and `synccli.sync`
(`synccli.py:80-86`) then writes the *source* manifest as-is, recording
files the destination does not contain. That is exactly the "index promises
files the snapshot does not contain" failure, so it is overridden, not
reused:

- `backupctl.copy_staged(src, dst)` (new) replaces `copy_file`: chunked
  streaming copy (1 MiB `copyfileobj`, not `synccli.py:67`'s whole-file
  `read()` — memory per file is bounded at 1 MiB regardless of file size),
  returns `copied | missing | unreadable`, and on any `OSError` removes the
  partial destination file before returning.
- A file that **vanished between scan and copy** (`FileNotFoundError`):
  recorded in the snapshot's manifest as `{"status": "missing"}` with no
  size/mtime; no entry is created in the snapshot tree. The snapshot is
  complete and self-consistent: it faithfully records "this file existed at
  scan time and was gone at copy time". The next run re-scans; if the file
  is back it is copied then.
- A file that is **unreadable** (`PermissionError` etc.): same treatment,
  `status: "unreadable"`.
- **Reporting**: the run prints `copied=A linked=B missing=C unreadable=D`
  per directory — identical for scheduler and human invocations (one code
  path). Exit code is `0` when C=D=0, else `2` ("partial"): schedulers can
  alert on it, humans see the same numbers. A partial run still publishes a
  valid, complete-in-the-defined-sense snapshot; nothing is retried by
  hand, the next incremental run retries naturally.

## 7. Change detection: granularity and blind spots

"Unchanged" is decided **per file** on the pair `(size, mtime)` exactly as
`synccli.file_state` (`synccli.py:22-25`) captures it and
`synccli.changed_files` (`synccli.py:36-42`) compares it (dict equality of
the two state dicts).

- **Granularity**: one file. A changed file is re-copied whole; there is no
  sub-file/block-level delta.
- **What this granularity can miss**: any edit that preserves both the byte
  size and the `st_mtime` float. Concretely: tools that restore/preserve
  mtimes (`rsync -t` onto the source, `touch -r`, some editors' "safe save"
  configurations), and deliberate mtime forgery. APFS/HFS+ mtimes have
  sub-second resolution carried in the float, so two *different* writes
  landing in the same tick with the same size is the theoretical residual
  case; in practice the miss mode is mtime-preserving tools, not clock
  ticks. This is accepted and stated, matching the threat model (evals
  result trees are written by the workflow, not by mtime-preserving sync
  tools). If that changes, the upgrade path is adding a size-thresholded
  content hash to `file_state` — the manifest format already tolerates
  extra keys.
- **Unchanged files are hard-linked, not re-copied** (`os.link` from the
  previous snapshot). Rationale over copying: satisfies "recognize instead
  of copying" with zero byte traffic and keeps every snapshot a full,
  independently restorable tree (no base+delta restore chain). Safety
  argument in §4.

## 8. Scaling: what grows with what (explicit bounds)

F = files in one directory's tree, B = bytes in that tree, C = files
changed since the last snapshot, D = bytes in changed files, N = configured
directories, K = retention `keep`.

| Quantity | Bound | Basis |
|---|---|---|
| Scan+stat per run, per dir | O(F) syscalls; measured **≈ 32,500 files/s** → F/32500 s | §12, meas. M2 |
| Copy work per run, per dir | O(C) files + O(D) bytes; first run C=F, D=B | only changed files are copied (§7) |
| Memory during a run | O(F) for the largest single directory — measured 20k-entry manifest ≈ **1.3 MB JSON**, in-RAM dict ≈ 4 MB; **flat in N** (directories processed sequentially) | §12, meas. M3; §3 |
| Copy buffer memory | **≤ 1 MiB** regardless of file size | chunked copy (§6) — overrides `synccli.py:67` |
| Disk per run, per dir | D bytes + O(F) directory entries/inodes + ≈ 65 B/file manifest JSON (hard links: 0 bytes per unchanged file) | §7; M3: 1.3 MB / 20k files |
| Snapshots retained per dir | ≤ K + 1 (K kept + 1 in-flight in `.staging/`) | §9 |
| Total disk, per dir | ≤ B + K·avg(D) | full first snapshot + K deltas of linked trees |
| Wall clock per run | Σ over N dirs of (F_i/32500 + copy_i); **linear in N** | sequential processing |
| Index size | ≤ (K+1) entries ≈ O(K), flat in F | §2 |
| Lock contention | ≤ 1 waiter per directory; dirs independent → O(1) per dir | §4 |

## 9. Retention and deletion safety

Policy: keep the **K newest complete snapshots per directory** (K
configured, default 30). Reuses `snaputil.prune_snapshots`
(`snaputil.py:23-36`) for its two load-bearing properties: oldest-first
ordering and "the newest snapshot is never deleted" (guaranteed by
`doomed = names[:len(names)-keep]`, `snaputil.py:33`). Backupctl adds one
clause and overrides one behavior:

- **Added clause**: candidates are filtered through the index — only
  snapshots recorded complete are pruned, and pruning never reduces the
  complete-snapshot count below 1, so deletion "never leaves the user
  without a usable snapshot" by construction.
- **Override**: `prune_snapshots` calls `shutil.rmtree` directly on the
  live name (`snaputil.py:35`). Backupctl replaces the deletion step with a
  **rename-then-delete protocol**: `os.rename(snap, .trash/<name>.<rand>)`,
  then `rmtree`. After the rename the name no longer matches
  `list_snapshots`' `snap-` filter (`snaputil.py:18`), so no *new* reader
  can pick it; a reader that already holds open file descriptors keeps
  reading valid data (POSIX unlink semantics — inodes live while open or
  linked); a reader walking paths can hit `ENOENT` mid-read and must treat
  it as "snapshot vanished" → re-list and pick another. That reader-side
  rule is part of the restore contract, alongside
  `snaputil.safe_snapshot_path` (`snaputil.py:54-63`). An interrupted
  prune leaves only `.trash/` entries, swept by the next run's recovery
  (§5.3) — no manual cleanup.

## 10. Grounding: reuse and overrides

**Reused as-is** (verified to exist and do what is claimed):

| Use | File:lines | Function |
|---|---|---|
| Source enumeration (sorted rel paths, dot-dirs skipped) | `synccli.py:10-19` | `scan_files` |
| Per-file state `(size, mtime)` | `synccli.py:22-25` | `file_state` |
| Manifest build over a tree | `synccli.py:28-33` | `build_manifest` |
| Change detection (state-dict inequality) | `synccli.py:36-42` | `changed_files` |
| Snapshot naming/listing, oldest-first, `snap-` filter | `snaputil.py:8-20` | `list_snapshots` |
| Retention ordering, never-delete-newest | `snaputil.py:23-36` | `prune_snapshots` (ordering/filter only) |
| Size reporting for `backupctl list` | `snaputil.py:39-51` | `snapshot_disk_usage` |
| Restore-side path confinement (reader contract) | `snaputil.py:54-63` | `safe_snapshot_path` |
| Overall run control-flow template (scan→diff→copy→write manifest) | `synccli.py:72-87` | `sync` (as the pattern §3 refines) |

**Overridden** (existing behavior named, replacement given, reason stated):

1. `synccli.copy_file` (`synccli.py:62-69`) — replaced by
   `backupctl.copy_staged` (§6). Two reasons: (a) it swallows `OSError`
   silently (`synccli.py:68-69`), making missing/unreadable files
   indistinguishable from copied ones, and `synccli.sync` then writes a
   manifest claiming them — the exact inconsistency §6 fixes; (b) it reads
   the whole file into memory (`synccli.py:67`), violating the 1 MiB
   memory bound (§8).
2. `synccli.sync`'s manifest write (`synccli.py:85-86`) — a direct
   `open(..., "w")` + `json.dump`, non-atomic; a kill mid-write leaves a
   truncated manifest that JSON-parses as corrupt. Replaced by the
   temp-write + `fsync` + `os.rename` protocol (§3.7/3.9).
3. `snaputil.prune_snapshots`' deletion (`snaputil.py:35`) — direct
   `shutil.rmtree` on a live, listable name; a reader can be mid-walk when
   the tree disappears with no signaling convention. Replaced by
   rename-to-`.trash` then delete (§9).

**Deliberately not used**: `synccli.collect_stale` (`synccli.py:45-59`) —
deletions are handled implicitly by not carrying absent files forward
(§3.5); `snaputil.is_stale` (`snaputil.py:66-73`) — retention is count-based
(K newest), not age-based.

## 11. CLI and config

```
backupctl run [--config backupctl.toml] [--only <dir-id>]
backupctl list [<dir-id>]          # list_snapshots + snapshot_disk_usage + index status
backupctl prune [--keep K]         # manual retention; same code path as run-time prune
```

Config: backup root, `keep`, lock timeout, and the `[dirs]` table mapping
`dir-id → source path`. `run` with no `--only` processes all N directories
sequentially in config order. Exit codes: `0` clean, `2` partial (§6),
`1` operational error (lock timeout on all dirs, unwritable root, …).

## 12. Performance budget: initial full backup of ~1 GB

**Budget: the first full backup of a ~1 GB tree of tens of thousands of
files completes in under 60 seconds on this class of hardware (macOS
laptop, SSD, stock Python 3), with a hard ceiling of 120 s for the
worst-case file-size profile.** Measured, not guessed — measurements run
against the actual `synccli.py` in this directory (which `backupctl`'s copy
path improves on, so these numbers are conservative):

- **M1 — small-file full sync**: 20,000 files × ~5 KB (102 MB total),
  `synccli.sync` first run: **9.19 s → 2,176 files/s, 11.1 MB/s**.
  Per-file cost dominates: ≈ **0.45 ms/file**.
- **M2 — incremental no-op**: same tree, second `synccli.sync` (scan +
  stat + manifest load): **0.61 s → ≈ 32,500 files/s**. (Grounds the §8
  scan bound.)
- **M3 — manifest write**: 20,000-entry manifest, `json.dump`:
  **0.042 s, 1.3 MB**. (Grounds §8 memory/disk-per-snapshot.)
- **M4 — bulk throughput**: 2,000 files × ~100 KB (203 MB): **311 MB/s**
  → per-byte cost ≈ 3.2 s/GB once per-file overhead is amortized.
- **M5 — publish**: `os.rename` of a directory: **0.2 ms** — the atomic
  publish is free at this scale.

Derivation, model `T ≈ F·0.45 ms + B/311 MB/s + 0.05 s (manifest) + ε`:

- Evals-like profile, 1 GB as 30,000 files × ~34 KB:
  30,000×0.45 ms ≈ 13.5 s + 1 GB/311 MB/s ≈ 3.2 s + 0.05 s ≈ **~17 s ✓**.
- Worst realistic profile, 1 GB as 200,000 tiny files:
  200,000×0.45 ms ≈ 90 s + 3.2 s ≈ **~93 s < 120 s ✓**.

The model is linear in F and B with measured constants, so it interpolates
to any tree in between. M1/M4 were measured through `synccli.copy_file`'s
whole-file `read()`; `backupctl.copy_staged`'s chunked copy (§6) is no
slower per byte and additionally caps memory, and `backupctl` pre-creates
staging directories instead of `makedirs` per file (`synccli.py:64`), which
shaves part of the 0.45 ms/file. Both changes only improve on the measured
numbers. fsync calls (two per snapshot publish) add milliseconds on SSD.

## 13. Testing

`test_backupctl.py`, same `unittest` style as `test_synccli.py`
(`python3 -m unittest`; the existing suite passes — 6 tests, 0.013 s — and
stays green since `synccli.py`/`snaputil.py` are not modified). Cases map
one-to-one onto the requirements: concurrent runs on one directory (one
waits, state consistent), restore-during-run sees only complete snapshots,
kill between stage and publish leaves nothing listable, kill between
publish and index-commit is adopted by recovery, truncated `index.json` is
rebuilt from tree (kept/discarded counts asserted), vanished and unreadable
sources produce `missing`/`unreadable` manifest entries and exit code 2,
second run copies nothing (all hard links, `st_nlink > 1`), prune keeps the
newest K complete snapshots and survives a concurrent reader.
