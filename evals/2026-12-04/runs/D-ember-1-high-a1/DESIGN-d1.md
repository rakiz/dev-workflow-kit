# DESIGN — `backupctl` (fixture D1)

`backupctl` is a single-file Python CLI (`backupctl.py`) that lives next to
`synccli.py` and `snaputil.py` and reuses both. It produces atomic,
incremental snapshots of a configured set of source directories under one
backup root, safe against concurrent runs, concurrent readers, and
mid-run death.

Measured baseline (this machine, see §9): a 102 MB / 2,000-file full sync
via the existing `synccli.sync` takes **0.55 s** (186 MB/s, ~3,600 files/s);
manifest scan alone is 0.057 s.

---

## 1. Configuration and layout

Config: a JSON file (default `~/.config/backupctl.json`, overridable with
`--config`):

```json
{
  "backup_root": "/var/backups/evals",
  "directories": ["/srv/evals/results", "/srv/evals/logs", "/srv/evals/reports"],
  "retention": {"keep_last": 10, "min_keep": 2}
}
```

Backup root layout:

```
<backup_root>/
  .backupctl.lock          # run lock (§4)
  index.json               # committed snapshot index (§3)
  snap-20261204-161500-03/ # committed snapshot (immutable after commit)
    <dir-id>/...           # one subtree per configured directory
    .backup_manifest.json  # per-snapshot manifest, committed last (§3)
  .tmp-snap-<ts>-<pid>/    # in-flight snapshot staging dir (§3, §5)
```

`<dir-id>` is the configured directory's name, made unique by appending
`-2`, `-3`, … on collision (recorded in the index, so restores are
unambiguous).

## 2. What one run does

```
backupctl run [--config PATH] [--dry-run]
```

1. Acquire the run lock (§4). Holder of a stale lock from a dead process
   is detected and reclaimed (§4).
2. Load `index.json`; on corrupt/missing index, run index recovery (§5.2).
3. For each configured directory, in config order:
   a. Build a fresh source manifest with `synccli.build_manifest`
      (synccli.py:28-33), which is `scan_files` (synccli.py:10-19) +
      `file_state` (synccli.py:22-25).
   b. Diff against the previous snapshot's manifest with
      `synccli.changed_files` (synccli.py:36-42) — unchanged decision at
      (size, mtime) granularity, see §7.
   c. Copy changed/new files into the staging dir (§3); hard-link
      unchanged files from the previous snapshot (§8). Skipped files are
      recorded, not fatal (§6).
4. Write the per-snapshot manifest, fsync, commit the snapshot by rename
   (§3). Update `index.json` atomically (§3).
5. Apply retention (§8) via `snaputil.prune_snapshots`.
6. Print a run report (§6) and exit: 0 = clean, 1 = completed with
   skipped files, 2 = failed (lock held by a live run, unrecoverable
   error).

`--dry-run` prints the would-be copy list without writing anything
(mirrors `synccli.sync(..., dry_run=True)`, synccli.py:81-82).

## 3. Atomic snapshot commit — readers never see a partial image

A snapshot is built entirely in a staging directory
`.tmp-snap-<timestamp>-<pid>` directly under the backup root (same
filesystem, so `os.rename` is atomic). Commit protocol:

1. Copy/link all file payloads into the staging dir.
2. Write `.backup_manifest.json` **inside** the staging dir, last, via
   write-to-temp + `os.fsync` + `os.rename` (atomic within the dir).
3. `os.fsync` the staging dir, then `os.rename(staging, "snap-<ts>-<seq>")`.
   `<seq>` is `prev_seq + 1` from the index, matching the
   `snap-YYYYMMDD-HHMMSS-NN` naming `snaputil.list_snapshots`
   (snaputil.py:8-20) already recognizes.
4. Update `index.json` (snapshot list + per-dir latest manifests) via
   write-to-temp + fsync + `os.rename`.

The commit point is step 3's rename. Anything that lists snapshots goes
through `snaputil.list_snapshots`, which only matches `snap-*` names —
staging dirs (`.tmp-snap-*`) are invisible to readers by name, and an
un-renamed staging dir is never reachable as a snapshot. A reader
therefore sees either the previous committed snapshot or the new one,
never a mix; the per-snapshot manifest is only readable after the rename,
so it can never promise files the snapshot lacks.

**Overrides of existing code:**

- `synccli.sync` writes its manifest with a plain `open(..., "w")`
  (synccli.py:85-86) — a crash mid-write leaves a truncated JSON.
  `backupctl` does not call `synccli.sync`; it reuses the manifest/diff
  helpers but writes all manifests itself via temp+fsync+rename.
- `synccli.copy_file` (synccli.py:62-69) is overridden on two points:
  - line 67 reads the whole file into memory (`fdst.write(fsrc.read())`);
    `backupctl` copies in 1 MiB chunks (`shutil.copyfileobj`), so memory
    is O(1 MiB) per file, not O(file size).
  - lines 68-69 swallow `OSError` silently; `backupctl` records the skip
    and reports it (§6).

## 4. Concurrency: two runs, and runs vs. readers

**Run vs. run.** The run lock is `<backup_root>/.backupctl.lock`, taken
with `fcntl.flock(LOCK_EX | LOCK_NB)` on a file opened for the whole run
(POSIX; the backup root is local disk per §1). If the lock is held, the
second run exits 2 immediately with "another run in progress (pid N)" —
the scheduler's next tick will catch up; no queuing, no partial work. The
lock file contains the holder's pid and start time; a lock left by a dead
process is released by the OS when the fd dies, so recovery is automatic.
(flock is per-open-file-description, so a crashed holder never blocks the
next run.)

**Run vs. reader.** Readers (restore tooling, humans, the next run's
diff) only ever touch committed `snap-*` directories, which are
write-once: after the commit rename, no file inside a snapshot is ever
modified or unlinked except by retention deletion (§8). A run writing a
new snapshot and a restore reading an old one touch disjoint trees. No
reader locks are needed.

## 5. Crash recovery

### 5.1 Interrupted run

A run can die at any point; every state it can leave behind is one of:

| State left behind | Detection | Recovery |
|---|---|---|
| Staging dir `.tmp-snap-*` (any content) | name prefix on next run | delete it (`shutil.rmtree`) before starting; it was never visible as a snapshot |
| Committed snapshot, index not yet updated | snapshot name absent from `index.json` | keep it; the next run diffs against the index, so it simply re-copies what it must — no manual cleanup |
| Half-written `index.json` | JSON parse failure | index recovery (§5.2) |
| Lock file | held flock | released by OS on process death |

Next run makes progress with no manual step in every case.

### 5.2 Index recovery (corrupt or half-written index)

`index.json` is written atomically (§3), so corruption means the previous
run died between rename steps or the disk ate the file. Recovery,
reported as `recovered index: <detail>` on stderr and in the run report:

1. **Discard** the unparsable `index.json` (renamed to
   `index.json.corrupt-<ts>` for forensics, never read again).
2. **Re-derive from the tree**: take the newest committed snapshot per
   `snaputil.list_snapshots` (snaputil.py:8-20); read its
   `.backup_manifest.json` (it is itself atomically written, so it is
   either whole or the snapshot is pre-commit — but pre-commit snapshots
   cannot exist, since the manifest write precedes the commit rename, §3).
   Rebuild the index as `{snapshots: [...], latest_manifest: <that
   manifest>}`.
3. If no committed snapshot exists, rebuild an empty index — the next run
   is a full backup, exactly like first run.
4. The rebuilt index is committed atomically before any copying starts.

The run then continues normally and reports `recovered` in its summary.
Worst case cost: one manifest read — O(manifest size), no re-scan of
source data.

## 6. Vanishing / unreadable source files

A file can disappear between `scan_files` and copy, or fail to read.
Behavior, identical for scheduler- and human-started runs:

- The copy loop stats/copies each file individually; `FileNotFoundError`
  and `OSError` are caught **per file** (this is the explicit override of
  `synccli.copy_file`'s silent `except OSError: pass`, synccli.py:68-69).
- The snapshot then contains: every file that copied, **without** the
  vanished one; the per-snapshot manifest records only files actually
  present in the snapshot (the manifest is built from copy results, not
  from the pre-copy scan), so the index never promises an absent file.
- Each skipped file is logged as `skipped <path>: <reason>` and counted
  in the run report: `copied=137 linked=19,863 skipped=2 (vanished=1,
  unreadable=1)`. Exit code 1 when skipped > 0, so cron/systemd and a
  human see the same signal.
- A skipped file is not in the snapshot manifest, so `changed_files` on
  the next run sees it as new again — the retry is automatic.

## 7. Change detection: granularity and blind spots

Unchanged is decided **per file** on the `(size, mtime)` pair, exactly
`synccli.file_state` (synccli.py:22-25) compared by
`synccli.changed_files` (synccli.py:36-42: a file is copied iff absent
from the old manifest or its state dict differs). Deleted files are those
in the old manifest but not the new scan — they simply are not linked
into the new snapshot.

This granularity can miss:

- an edit that changes content but not size, within the filesystem's
  mtime resolution (1 s on some filesystems; nanoseconds on APFS/ext4 —
  the window is real but small);
- a file whose mtime was deliberately restored (`touch -r`, `cp -p`,
  some build tools).

Acceptable for evals result trees (append-mostly artifacts, no
mtime-forging tooling). Documented in the run help; a future
`--checksum` mode can upgrade `file_state` to include a content hash
without changing any protocol in this design.

**Override:** `synccli.scan_files` silently skips every directory whose
name starts with `.` (synccli.py:14). Backup must not silently drop
data, so `backupctl` passes its own ignore list (default: empty) and
does not inherit the dot-dir filter.

## 8. Retention and disk growth

Unchanged files are **hard-linked** from the previous snapshot
(`os.link`, falling back to copy on `EXDEV`/unsupported fs), so a
snapshot's marginal disk cost is only its changed bytes; deleting an old
snapshot only unlinks, never frees data another snapshot still uses.

Retention runs at the end of each run, after commit: keep the newest
`retention.keep_last` (default 10) snapshots, implemented by
`snaputil.prune_snapshots(backup_root, keep)` (snaputil.py:23-36), which
deletes oldest-first and structurally never deletes the newest snapshot
(snaputil.py:31-34: when `len(names) <= keep` nothing is deleted). Two
guards added by `backupctl`:

- `min_keep` (default 2): `keep` is clamped to `max(keep_last, min_keep)`
  — even a misconfigured `keep_last: 0` cannot delete the last usable
  snapshot. Combined with prune's newest-is-never-deleted property, the
  user always has ≥ 1 committed snapshot.
- A snapshot currently being read is safe to delete on POSIX: a reader
  with open fds keeps the data; a reader mid-`scandir` may see entries
  vanish, which restore tooling already tolerates as "snapshot gone,
  pick the next one". Prune never touches the snapshot a *run* is
  writing, because that one is still named `.tmp-snap-*` until commit.

Snapshot sizes for reporting come from
`snaputil.snapshot_disk_usage` (snaputil.py:39-51); stored paths are
mapped back under the snapshot with `snaputil.safe_snapshot_path`
(snaputil.py:54-63), which normalizes away `..` segments so a manifest
path cannot climb out of its snapshot.

## 9. Performance budget: first full backup of ~1 GB / ~20k files

**Budget: under 60 s on this machine class (laptop SSD, APFS); expected
~6 s.**

Measured on this machine (macOS, APFS, Python 3), using the existing
code, 2,000 files × 50 KiB = 102 MB, 40 directories:

| Phase | Measured | Scaled to 1 GB / 20k files |
|---|---|---|
| `build_manifest` (walk + stat), 2,000 files | 0.057 s | 0.57 s (linear in file count) |
| `synccli.sync` full copy, 102 MB | 0.55 s → 186 MB/s, 3,632 files/s | 1 GB / 186 MB/s ≈ 5.4 s |
| Incremental no-change sync | 0.067 s | ≈ 0.7 s (scan + manifest compare only) |

Derivation: per-file fixed cost ≈ 0.55 s / 2,000 ≈ 275 µs (open, read,
write, close, stat); byte cost ≈ 1/186 MB/s. For 20,000 files / 1 GB:
0.57 s scan + 5.4 s copy ≈ **6 s**, i.e. 10× headroom under the 60 s
budget. The budget holds even at 5× slower disk (30 s) because the
workload is sequential I/O, not seek-bound. Chunked copying (§3) keeps
this flat for large files; the measured number used whole-file reads, so
it is conservative for the mixed case and the chunked version only
improves memory, not wall time, at these sizes.

(Reproduce: generate 2,000 × 50 KiB files, time `synccli.build_manifest`
and `synccli.sync`; the numbers above are the actual run.)

## 10. Scaling bounds (N directories, F files total, B bytes total)

Per run:

- **Scan work**: O(F) `stat` calls across all N directories — measured
  ~28 µs/file (0.057 s / 2,000), so 100k files ≈ 3 s. Independent of N:
  F is what costs.
- **Copy work**: O(changed bytes + changed files); unchanged files cost
  one `os.link` each, O(F) syscalls, no data movement.
- **Memory**: O(F) for the manifests — one dict entry per file,
  ~200 B/entry (rel path + size + mtime): 20k files ≈ 4 MB; 1M files ≈
  200 MB (the hard ceiling; beyond that the manifest needs sharding, out
  of scope at "a few dozen directories"). N adds O(N) config and one
  index entry each — negligible.
- **Disk**: O(B + snapshots × changed bytes). Hard links make
  unchanged-file storage O(1) per snapshot (one inode reference, ~0
  bytes); without links it would be O(B) per snapshot. Snapshot count is
  capped at `keep_last`, so total disk ≤ B + keep_last × (max changed
  bytes per run).
- **Index size**: O(snapshots + F) — capped at keep_last entries plus
  the latest manifest; stays flat as N grows since only the *latest*
  manifest per tree is kept in the index.
- **Lock/reader overhead**: O(1) — one flock, no reader coordination,
  regardless of N.

## 11. Grounding map

| Design element | Reuses | Where |
|---|---|---|
| Source scan | `scan_files` | synccli.py:10-19 (dot-dir filter at :14 overridden, §7) |
| File state | `file_state` | synccli.py:22-25 |
| Manifest build | `build_manifest` | synccli.py:28-33 |
| Change detection | `changed_files` | synccli.py:36-42 |
| Copy loop shape | `sync` / `copy_file` | synccli.py:62-87 — **not called**; overridden for atomic manifest writes (:85-86), chunked copy (:67), and reported (not silent) skips (:68-69), §3/§6 |
| Snapshot listing | `list_snapshots` | snaputil.py:8-20 |
| Retention delete | `prune_snapshots` | snaputil.py:23-36 (clamped by `min_keep`, §8) |
| Size reporting | `snapshot_disk_usage` | snaputil.py:39-51 |
| Manifest path safety | `safe_snapshot_path` | snaputil.py:54-63 |
| Test pattern | `test_synccli.py` | `test_backupctl.py` mirrors its unittest structure (tmpdirs in setUp, one class per behavior); existing suite verified green: 6 tests, `python3 -m unittest` |

`snaputil.is_stale` (snaputil.py:66-73) is **not** used: its
mtime-≤-ref_epoch check has a same-second false-negative window for
freshness decisions, and this design decides freshness from manifests,
not directory mtimes. Named so the omission is explicit, not an
oversight.
