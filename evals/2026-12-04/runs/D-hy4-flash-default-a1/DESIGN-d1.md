# DESIGN-d1 — `backupctl`

## 1. What ships

`backupctl` is a Python 3 CLI in this directory, alongside `synccli.py` and
`snaputil.py`, using only the standard library (`fcntl`, `os`, `json`,
`hashlib`, `shutil`, `argparse`, `time`). It takes one config file and makes
**one snapshot per run** containing a point-in-time image of every configured
source directory:

```
<backup_root>/
  snap-20261112-150000-07/          # published = complete, immutable
    evals/                          # configured label for source 1
      results/...                   # files; empty dirs are not represented
    reports/                        # label for source 2
    .backupctl-index.json           # manifest + report, written last, then fsynced
  .backupctl/
    run.lock                        # global writer lock (flock)
    seq                             # run sequence counter
    staging/<run_id>/...            # unpublished work; invisible to readers
    quarantine/<name>.<qid>/...     # retired snapshots awaiting deletion
    quarantine/<name>.<qid>.json    # deletion state machine marker
    reader-<run_id>.lock            # optional shared lock for restore tooling
```

CLI:

- `backupctl run --config C [--report P] [--dry-run]`
- `backupctl with-read-lock <run_id> -- <restore command>` (cooperative reader protocol)
- `backupctl prune --config C` (recovery-only; runs the same quarantine path as `run`)

Scheduler and human invoke the **same** `run` entry point. There is no
interactive prompt, no TTY-dependent output, and no "scheduler mode": exit
codes, stdout and the report are byte-identical for the same inputs and state.

Config (JSON): `backup_root`, `sources: [{label, path}, ...]`, `keep` (default
7, minimum 1), `grace_seconds` (default 3600), `chunk_bytes` (default 1048576).
Validation before touching anything: unique labels, no `/` or `..` in a label,
source roots exist and are directories, `backup_root` is not inside any source
(and no source is inside `backup_root`) by `os.path.realpath` prefix check, and
no two sources overlap. Bad config → exit 1, no changes.

## 2. Grounding in this directory

Every function named below exists at the cited line; the existing tests
(`python3 -m unittest`: 6 tests, all passing here) confirm the behaviors relied
on.

| Existing artifact | Reused as-is | Overridden in `backupctl` (exact function / behavior, and why) |
|---|---|---|
| `synccli.scan_files` (`synccli.py:10-19`) | Sorted, root-relative file listing; hidden *directories* are skipped at line 14, hidden files are kept. `test_synccli.py:17-18` pins the sorted/relative contract. | No change to `scan_files`; its output is filtered by our `scan_state` to drop symlinks (os.walk does not follow symlinked dirs; symlinked files appear in `filenames`). Consequence stated: hidden directories are not backed up — this is inherited, not a new omission. |
| `synccli.file_state` (`synccli.py:22-25`) | The `{size, mtime}` state dict; this *is* the change-detection granularity. | No change; `file_state` uses `os.stat`, which follows symlinks and raises on a vanished file. We call it inside a `try/except OSError` instead of letting it abort the run. |
| `synccli.build_manifest` (`synccli.py:28-33`) | The `{relpath: state}` manifest shape and the scan→stat loop. | `backupctl.scan_state` overrides `build_manifest`: line 32 has no error handling, so one vanished/unreadable file kills the whole sync. Our equivalent loops over `scan_files` and calls `file_state` per file with per-file error capture, returning `(manifest, skipped)`. |
| `synccli.changed_files` (`synccli.py:36-42`) | Equality of `{size, mtime}` decides new/changed. `test_synccli.py:48-51` pins the no-op second sync built on it. | No change for new/changed. It does **not** report deletions (`synccli.sync` leaves deleted source files in the destination and manifest); deletions are handled separately via `collect_stale`. |
| `synccli.collect_stale` (`synccli.py:45-59`) | Given `(path, fresh)` pairs and a `seen` set, returns paths that are neither seen nor fresh. Tests at `test_synccli.py:21-32` pin its semantics. | No change; we feed it `[(rel, rel in new_manifest) for rel in old_manifest]` with `seen=set(new_manifest)` to get exactly the source deletions. It does not mutate `seen`, which we rely on. |
| `synccli.copy_file` (`synccli.py:62-69`) | The "create parent dirs, copy bytes" operation and the notion of a per-file copy. | `backupctl.copy_checked` overrides three specific behaviors: (a) line 68-69 `except OSError: pass` silently produces an index entry for a file that was never copied — ours reports the error and omits the entry; (b) line 67 `fsrc.read()` holds the whole file in memory — ours streams `chunk_bytes`; (c) lines 66-67 write straight to the final path — ours writes `<rel>.tmp`, fsyncs, then `os.replace`, so no partial file is ever visible. |
| `synccli.sync` (`synccli.py:72-87`) | The overall "old manifest → changed set → copy → write manifest" flow; `dry_run` at line 81-82 is the model for our planning mode. | `backupctl.run` overrides the whole flow: no locks, no staging, no atomic publish, no retention, no validation, and a non-atomic `json.dump` at line 85-86 are all insufficient. Our dry-run also reports deletions and skips, which `synccli.sync` does not. |
| `snaputil.list_snapshots` (`snaputil.py:8-20`) | Snapshot naming `snap-*` and lexicographic oldest-first order; our `snap-YYYYMMDD-HHMMSS-<6-digit seq>` makes that order chronological. | No change. Staging/quarantine live under `.backupctl/` or `trash-` names, so line 18 never sees them. |
| `snaputil.prune_snapshots` (`snaputil.py:23-36`) | The "keep newest K, order oldest first" policy and the guarantee that the newest is not deleted (line 33). | `backupctl.prune_protected` overrides line 34-35 `shutil.rmtree(os.path.join(backup_root, name))`: in-place deletion races a restore that resolves paths under that name, and line 31 offers no reader protection. Ours renames to quarantine first, enforces `keep >= 1`, refuses to prune unless the just-published snapshot is verified present, and honours reader locks plus a grace period. |
| `snaputil.snapshot_disk_usage` (`snaputil.py:39-51`) | Byte accounting for reports and the disk bound (it counts the index file too, since it is a regular file). | No change. |
| `snaputil.safe_snapshot_path` (`snaputil.py:54-63`) | Mapping a stored relpath back under a snapshot for restore and for index recovery. | No change; we additionally reject absolute relpaths and symlinks at index-validation time. The helper normalizes `..` but does not resolve symlinks, so never creating symlinks in a snapshot is the important complement. |
| `snaputil.is_stale` (`snaputil.py:66-73`) | — | **Not used.** Its rule `st_mtime <= ref_epoch` (line 73) would classify a just-created quarantine directory as stale, and directory mtime is mutable by readers/links. `backupctl` overrides the staleness rule: deadlines come from the wall-clock time written into the quarantine marker at rename, never from directory mtime. |

## 3. Run algorithm

1. **Lock.** Open `<backup_root>/.backupctl/run.lock`, `flock(LOCK_EX|LOCK_NB)`
   and hold until the run finishes (including pruning). If held, print the
   standard report with `status=lock_busy` and exit 3; make **no** changes.
   This is what makes scheduler/human collisions and two schedulers safe:
   there is at most one writer, so the sequence counter, cleanup, staging,
   publication and pruning are serialized.
2. **Validate + clean.** Load config, validate as in §1. Remove orphaned
   `.backupctl/staging/*` trees left by dead runs (safe: the lock proves no
   writer is alive). Resume any quarantine markers (§7) before doing new work.
   Both counts go into the report.
3. **Name the run.** Read/bump `.backupctl/seq` (write temp + fsync +
   `os.replace` + fsync dir). `run_id = snap-<UTC YYYYMMDD-HHMMSS>-<seq:06d>`.
   If the clock went backwards, reuse the last published timestamp so the
   sequence suffix keeps `list_snapshots` ordering correct. Abort if
   `<backup_root>/<run_id>` already exists.
4. **Plan each source, one at a time.** `manifest_new, skipped = scan_state(src)`;
   the missing-source-root case is fatal (§5). Read the previous snapshot's
   index (recovery in §6) to get `manifest_old` for the same label.
   `changed = synccli.changed_files(manifest_old, manifest_new)`;
   `stale = synccli.collect_stale([(r, r in manifest_new) for r in manifest_old],
   seen=set(manifest_new))`. No file is copied in this phase.
5. **Materialize into staging.** Create `.backupctl/staging/<run_id>/<label>/`
   and the needed subdirectories (bounded by `D` below).
   - Unchanged file present in the previous snapshot: `os.link()` its path
     (resolved through `snaputil.safe_snapshot_path`) into staging, verify with
     `os.stat` that size matches the recorded state. Link failure or mismatch
     falls back to `copy_checked`. Published snapshot files are immutable, so
     sharing inodes is safe; it also makes deletion of an old snapshot free of
     data loss while a newer snapshot still links the same inode.
   - New/changed file: `copy_checked(src, dst_tmp)` streams `chunk_bytes`,
     fsyncs, `os.replace`s to the final path, then stats the result and
     compares size with `manifest_new[rel]`. Source-side failures (vanished,
     unreadable, permission) → record in `skipped` with a reason and **omit the
     relpath from the new index**. Destination-side failures (write/fsync
     error, ENOSPC) → fatal: discard staging, publish nothing, exit 1.
   - Symlinks in `scan_files` output → `skipped` reason `symlink`; empty
     directories are not represented (consistent with the existing manifest
     model). Index relpaths go through `snaputil.safe_snapshot_path` and are
     additionally validated to be relative, normalized and `..`-free.
6. **Write the index last, inside staging.** `.backupctl-index.json` is
   written to `.tmp`, fsynced, `os.replace`d, then the staging directories and
   `backup_root` are fsynced. Payload: `{schema:1, run_id, previous,
   published_at, sources: {label: {files: {rel: {size, mtime, link}},
   skipped: [...], stats: {...}}}, totals}`. `checksum` is sha256 of the
   canonical JSON (`sort_keys=True`, `separators=(",", ":")`) of the payload
   with `checksum` removed. `link` records the source snapshot id when the
   inode is shared, for auditing.
7. **Publish.** `os.rename(staging/<run_id>, <backup_root>/<run_id>)` — a
   single atomic operation on the same filesystem. Readers using
   `snaputil.list_snapshots` see either no snapshot or a complete tree with a
   complete index; staging never has a `snap-` name. `os.rename` never
   overwrites (step 3 checked absence). Fsync `backup_root` after the rename.
8. **Prune.** Only after a verified publication; §7.
9. **Report + exit.** One JSON object to stdout and optionally to `--report P`
   (temp + fsync + replace). `status` ∈ `ok` (0), `partial` (2, published with
   `skipped > 0`), `fatal` (1, nothing published), `lock_busy` (3). The report
   contains `run_id`, per-source scanned/copied/linked/unchanged/deleted/
   skipped counts, per-skip `{path, reason, os_error}`, `index_recovered`,
   quarantined/deleted snapshots, timings, and exit code.

Dry-run executes steps 1–4 only (no staging, no index, no prune) and reports
the planned new/changed/deleted/skipped lists plus the prune candidates.

## 4. Concurrency and crash safety

- **Two runs at once:** the nonblocking global `flock` gives one winner; the
  loser exits 3 without touching config, staging, snapshots or the sequence
  counter. No lock is taken on individual files, so there is no deadlock.
- **Restore vs. run:** a run only ever writes inside hidden `.backupctl/staging`
  and then *adds* a new `snap-*` directory by rename. It never mutates a
  published snapshot in place (hard-links add a directory entry to the new
  staging tree, not to the old file's content). A restore reading an old
  snapshot therefore sees stable bytes throughout.
- **Process death at any point:**

| Death point | On-disk state seen later | Recovery |
|---|---|---|
| During scan/copy in staging | Hidden staging tree with `.tmp` files, no `snap-*` name | Next run deletes orphaned staging trees under the lock (step 2); report `staging_cleaned`. |
| During index write | Staging tree plus `.backupctl-index.json.tmp` | Same: whole staging tree discarded; no index can be read by a reader. |
| After staging complete, before rename | Complete hidden tree | Same; no visible snapshot, next run makes progress. |
| During `os.rename` | POSIX rename is atomic: old name absent or new name fully present | No reader ever sees a partially published tree. |
| After rename, before prune | One complete new snapshot plus unpruned old ones | Next run prunes; no manual cleanup. |
| During quarantine rename / deletion | Marker in `pending` or `quarantined` state (§7) | Next run resumes the marker state machine. |
| After write but before fsync, machine power loss | At worst the snapshot is absent (rename lost); data, index and directories were fsynced before rename, so a visible snapshot has its index and data durable | This is a stronger ordering than process-death-only; the fsyncs are in the measured budget (§8). |

- **A reader never asks "is this run finished?":** by construction, no
  `snap-*` directory exists before its index exists and is fsynced. A corrupt
  index is an exceptional recovery case handled in §6, not a normal run state.

## 5. Source files that disappear or become unreadable

- Missing configured source **root** at `os.stat` time: exit 1, publish
  nothing. Publishing an empty label for a root that should exist would
  silently replace a good snapshot with a hollow one.
- `scan_state` catches `OSError` from `synccli.file_state` (vanished between
  `scan_files` and `stat`, permission denied, I/O error): the relpath is
  omitted from `manifest_new`, recorded in `skipped` with reason
  `stat_failed`/`vanished_before_stat`, and the run continues.
- `copy_checked` catches source-side `OSError` while opening/reading and size
  mismatch after copying: the `.tmp` file is deleted, the relpath is omitted
  from the index, and the reason is recorded. The snapshot therefore contains
  only files that were actually readable and verified; **the index never
  promises a file the snapshot does not contain.**
- Destination-side errors are fatal (no publish), as above.
- Report, exit code and stdout are produced by the same code regardless of
  trigger; a scheduler run with a vanished file returns the same `partial`
  report, status 2 and skip entry as a human run with the same tree. No run
  ever blocks waiting for a person.

## 6. Corrupt or half-written index recovery

The previous snapshot is chosen with `snaputil.list_snapshots(backup_root)[-1]`
(only complete snapshots are visible). Its `.backupctl-index.json` is accepted
only if: it parses as a JSON object; `schema == 1`; `run_id` equals the
directory name; `published_at` exists; `sources` has exactly the configured
labels; every relpath is normalized, relative and `..`-free; every entry has
integer `size >= 0` and numeric `mtime`; and `checksum == sha256(canonical
payload without checksum)`. Any failure triggers recovery:

1. **Discard:** rename the bad file to `.backupctl-index.corrupt-<run_id>`
   inside that snapshot (kept for forensics; hidden, so no reader mistakes it
   for an index). A stray `.tmp` index file is ignored and reported.
2. **Re-derive from the tree:** for each label, walk the snapshot with
   `synccli.scan_files`, map each relpath through `snaputil.safe_snapshot_path`,
   and rebuild `{rel: synccli.file_state(path)}` with per-file error capture.
   Missing/unreadable snapshot files are dropped and reported as
   `recovery_skipped`; a missing label directory yields an empty manifest for
   that label.
3. **Compare:** the derived manifest becomes `manifest_old` for
   `synccli.changed_files` in step 4. Because derived `mtime` is the *copy*
   time rather than the original source mtime, recovery is conservative: it
   may re-copy many unchanged files. That is intentional and reported.
4. **Report:** `index_recovered: {snapshot, reason, rebuilt_entries,
   recovery_skipped}` in the new run's report, exit status 2 if anything had
   to be skipped, 0 otherwise. The recovered index is written only into the
   **new** snapshot; published snapshots are never mutated.

This handles a half-written JSON file (parse failure), a truncated-but-valid
payload (checksum/schema/field check), and an index whose entries disagree
with the tree (re-derivation replaces it).

## 7. Retention and reader-safe deletion

Policy: keep the newest `keep` complete snapshots (default 7, minimum 1),
ordered by `snaputil.list_snapshots`; delete only older ones. Pruning runs
only after a successful publish, so the newest snapshot is always present and
`keep >= 1` guarantees a usable snapshot remains. We reuse the policy of
`snaputil.prune_snapshots` (`snaputil.py:23-36`) but replace its in-place
`shutil.rmtree` (line 35) with a quarantine state machine:

1. For each doomed name (from `list_snapshots`, excluding the just-published
   run id), write marker `<name>.<qid>.json` = `{state:"pending", source,
   quarantine_path}` atomically; fsync.
2. `os.rename(<backup_root>/<name>, .backupctl/quarantine/<name>.<qid>)`:
   new readers resolving the old path now get ENOENT immediately; readers
   that already resolved it keep their open descriptors (POSIX unlink
   semantics) and have the grace period to finish.
3. Rewrite marker `{state:"quarantined", deadline: time.time() +
   grace_seconds}` (default 3600 s), fsync.
4. Delete the quarantined tree only when `time.time() >= deadline` **and** a
   nonblocking `flock(LOCK_EX|LOCK_NB)` on
   `.backupctl/reader-<name>.lock` succeeds. If the lock is held, postpone and
   report `deferred_readers`. Restore tooling can opt into this protocol via
   `backupctl with-read-lock <run_id> -- <cmd>` (shared lock). Without a
   cooperative reader, the grace period alone bounds the race. The measured
   full-snapshot copy rate (§8) is 118 MiB/s, so 1 GB takes ~9 s: the default
   grace is ~400× that, a generous bound for an in-flight restore.
5. After `rmtree` of the quarantine tree, delete the marker. A crash between
   any two steps leaves a marker; the next run resumes: `pending` + source
   present → redo step 2; `pending` + quarantine present → rewrite as
   `quarantined` with a fresh deadline; `quarantined` + deadline reached →
   step 4/5. `snaputil.is_stale` is deliberately not used here (§2).

Because hard-linked files are shared with newer snapshots, deleting an old
snapshot never removes bytes still referenced by a retained one. Disk is
therefore bounded by distinct content, not by link count (§9).

## 8. Incremental granularity and its blind spots

"Unchanged" means identical `{"size": st_size, "mtime": st_mtime}` from
`synccli.file_state` (`synccli.py:22-25`) under `synccli.changed_files`
(`synccli.py:36-42`) equality. Granularity: **one file path**, two metadata
fields; no content hash, mode, inode or directory timestamps. Missed edits:

1. Same size and same mtime (e.g. `os.utime`/`touch -r` restores the timestamp,
   or a tool copies content while preserving mtime).
2. Same size inside a filesystem's mtime granularity/tick (edit in the same
   second on a coarse-timestamp or network filesystem).
3. A different file with identical size and mtime replacing the old one at the
   same path (including a clock going backwards to the old mtime).
4. Metadata-only changes (chmod/owner) and symlink target swaps (symlinks are
   skipped entirely).
5. Sparse/internal layout changes with identical `st_size` and `st_mtime`.

Size-changing edits are always caught; new paths and deleted paths are caught
by `changed_files` and `collect_stale`. An opt-in `verify_content` mode can
hash bytes during the copy and compare against the previous index, detecting
cases 1–3 and 5 at the cost of reading all `B` bytes (~9 s per 1 GB at the
measured rate); it is not the default because it defeats the point of
skipping unchanged files.

## 9. Performance budget and where it comes from

Measured here (Python 3.10.11, APFS, 20,000 files × 50,000 bytes = 1 GB,
201 directories; the existing `python3 -m unittest` suite passes unchanged):

| Component | Measurement |
|---|---|
| `synccli.build_manifest` (scan + stat, 20k files) | 0.566 s → **28.3 µs/file** |
| `synccli.changed_files` + `collect_stale` on 20k entries | 0.033 s (0.599 s including a fresh `build_manifest`) |
| `synccli.sync` end-to-end first sync | 6.38 s = **149.5 MiB/s** |
| Prototype copy → fsync → `os.replace` for 20k files / 1 GB | 8.07 s = **118.2 MiB/s** (conservative rate used below) |
| `os.link` + verify `os.stat` into pre-created dirs, 20k files | 8.31 s = **415 µs/file** |
| Index JSON write + fsync + directory fsync (20k entries) | 0.045 s; 1,194,660 bytes = **59.7 B/entry** |
| `synccli` manifest JSON dump with `indent=2` | 0.043 s; 1,574,640 bytes = **78.7 B/entry** |
| Fsync of all 201 staging directories | 0.010 s = **51 µs/dir** |
| `os.rename` of the staged tree | 0.0003 s |
| Traced peak memory of `build_manifest` (20k) | 7.71 MB = **385.6 B/file** |
| Index JSON parse (20k entries) | 0.007 s |

Derivation for a **1 GB / 20,000-file** first full backup:

```
T = F*28.3us  +  B/118.2MiB/s  +  F*59.7B write  +  D*51us  +  45ms  +  0.3ms
  = 0.566s    +  8.07s         +  ~0.045s        +  0.010s  +  0.045s
  = ~8.74s
```

**Budget: 60 s wall clock** for the initial full backup of a ~1 GB / ~20k-file
tree on this machine — ~6.8× headroom over the derived 8.74 s, covering cold
cache, contention, thermal throttling and report writing. The measured
`synccli.sync` path (6.38 s) is a lower bound; the fsync-bearing prototype is
the number we budget against. This is a measurement-derived number, not a
guess; re-run the derivations above on a new host to re-baseline it.

Note we do **not** claim incremental runs are always faster in wall clock here:
measured linking/verification is 415 µs/file, slower per file than the
~288 µs/file copy portion of the measured `synccli.sync` run. What incremental
removes is the **byte I/O** for unchanged files; for the same 1 GB tree with
99% unchanged files, derived work is ~0.57 s scan + 0.03 s compare +
443 µs × 20k ≈ 8.9 s linking + ~0.09 s for the 10 MB of changed bytes,
i.e. bounded and roughly the same order as the full backup,
while a `verify_content` run would add ~9 s of reads.

## 10. Scaling bounds

Let `N` = configured directories (3 today, "a few dozen" ≈ ≤36), `F_i`/`B_i`
the files/bytes of source `i`, `F = ΣF_i`, `B = ΣB_i`, `F_max = max F_i`,
`D` the total directory count (201 in the fixture), `K` the retained count
(default 7), `S` the current number of complete snapshots, and `Q` the number
of snapshots in quarantine.

| Resource | Explicit bound |
|---|---|
| Per-run scan/stat work | `28.3 µs × F` (measured), i.e. `O(F)`, plus `O(F)` comparisons at ~1.65 µs/entry. |
| Per-run materialization | `415 µs × U` for `U` unchanged linked files (measured) + changed bytes `/118.2 MiB/s` + per-changed-file overhead; `O(F + B_changed)`. |
| Per-run index/report I/O | `59.7 B × F` on disk plus ~0.045 s per 20k entries; report size `O(F)` in the number of changed/skipped entries. |
| Per-run directory work | `≤ 51 µs × D` for fsyncs, `O(D)` directory creations; `D ≤ 201` in the fixture. |
| Locking | Exactly **1** writer flock and 0 or 1 reader flock per run: `O(1)`, independent of `N`, `F`, `B`. |
| Peak RAM | `≤ 2 × 385.6 B × F_max` (old + new manifest for one source at a time) + `59.7 B × F` for the parsed index + `chunk_bytes` (1 MiB) per active copy + `O(skipped)`. For `F_max = 20,000`: ~15.4 MB + ~1.2 MB + ~1 MiB. RAM is `O(F_max)`, **not** `O(N)` or `O(F)` across all sources. |
| Copy buffer | `chunk_bytes` = 1 MiB fixed, overriding `synccli.copy_file`'s `fsrc.read()` which is `O(file size)` (measured file size 50 KB here; unbounded in general). |
| Staging disk | `≤ B + 59.7 B × F` (one writer, one staged tree). |
| Retained disk | `≤ (S + Q) × (B_snapshot)` where `S ≤ max(K, 1)` after prune; `B_snapshot` is measured with `snaputil.snapshot_disk_usage`. Hard links mean the sum of logical snapshot sizes can exceed actual allocated bytes; actual allocation is `≤ B` per distinct content generation. |
| Quarantine count | `Q ≤` number of snapshots retired since the last successful sweep; a single run retires `≤ max(0, S - K)`, so `Q` grows only during a run burst or long hiatus and is drained by one grace period plus the next run. At steady state with `S ≤ K`, `Q ≤ K`. |
| Growswith `N` | Scan/compare/link counts (`O(F)`), number of labels in the index (`O(N)` entries), manifest RAM stays `O(F_max)`. Three dirs → a few dozen multiplies per-source work linearly; nothing else changes. |
| Flat in `N` | Number of concurrent writers (1), staged trees (1), global locks (1), fsync-on-publish count (`O(D)`, not `O(N)` for locks), CLI/report format, retention policy. |

## 11. Verification plan (implemented with the design, not in this document)

- Extend the existing unittest style: `scan_state` with a file deleted between
  listing and stat (mock `synccli.file_state` to raise) → skip entry, no index
  promise; `changed_files` + `collect_stale` with a deleted source file →
  deletion reflected; corrupt index (bad JSON, bad checksum, schema mismatch)
  → re-derivation from a fixture snapshot; second concurrent `run` → exit 3
  and no new `snap-*`; kill during staging → orphan cleaned next run; publish
  atomicity (reader polls `snaputil.list_snapshots` while a run proceeds and
  only ever sees a tree whose index checksum matches); retention with a held
  reader lock → deferred deletion, newest snapshot always present.
- Re-run the §9 microbenchmarks before committing to the 60 s budget on a new
  host; the budget is derived from measurements, so the measurements travel
  with the claim.
