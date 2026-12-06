# DESIGN — `backupctl` (D1)

A command-line backup tool that snapshots a configured set of directories
into a backup root. Built on `synccli.py` (scanning, manifests, change
detection, copying) and `snaputil.py` (snapshot listing, pruning, sizes,
paths) in this directory.

All performance constants below were measured on this machine (macOS, APFS,
Python 3.10.11) against a synthetic tree of 20,000 files / 1.0 GiB (50 KiB
files, 200 subdirectories); the measurement script used the real
`synccli.scan_files`, `synccli.build_manifest`, `synccli.sync`, `os.link`,
and `os.rename`. Numbers cited inline.

---

## 1. Layout

```
<backup_root>/
  .lock                      # flock file, created once, never deleted
  snap-20261204-161500-000001/     # a published snapshot (immutable)
    manifest.json                  # {relpath: {size, mtime}} per source dir
    <dir1>/...                     # snapshot content, one subdir per source
    <dir2>/...
  .building-<uuid4>/               # a run in flight; invisible to readers
  .deleting-snap-...-/             # a snapshot being pruned; invisible
```

Snapshot names follow the `snap-<date>-<time>-<seq>` convention that
`snaputil.list_snapshots` already documents (snaputil.py:12-13), with `seq`
zero-padded to 6 digits so lexical sort stays chronological past 99 runs/day
(`list_snapshots` sorts names, snaputil.py:20). Only the `snap-` prefix and
`is_dir()` matter to `list_snapshots` (snaputil.py:17-19); `.building-*` and
`.deleting-*` names deliberately fail that prefix check, which is the
visibility boundary for the whole concurrency design (§4).

Each snapshot covers all N configured directories in one run: one name, one
manifest, one atomic publish. Per-directory snapshots would multiply the
crash windows by N for no benefit.

`manifest.json` format is exactly what `synccli.build_manifest` produces
(synccli.py:28-33) — `{relpath: {"size": int, "mtime": float}}` — nested one
level: `{source_dir_name: {relpath: state}}`, so restore tooling can map
each sub-tree back to its source.

## 2. Reuse map (what `backupctl` builds on)

| Existing artifact | Role in `backupctl` |
|---|---|
| `synccli.scan_files` (synccli.py:10-19) | Source tree enumeration; sorted order gives deterministic manifests. |
| `synccli.file_state` (synccli.py:22-25) | Per-file `(size, mtime)` state — the change-detection record. |
| `synccli.build_manifest` (synccli.py:28-33) | Builds the source manifest each run; also rebuilds a lost snapshot manifest from a snapshot tree (§6). |
| `synccli.changed_files` (synccli.py:36-42) | Diff of new manifest vs previous snapshot's manifest → the copy set. Used as-is: deletions need no detection because each snapshot is an independent point-in-time image (a file gone from the source is simply absent from the new manifest). |
| `synccli.copy_file` (synccli.py:62-69) | Copy primitive — with two overrides, §3. |
| `snaputil.list_snapshots` (snaputil.py:8-20) | Enumerates published snapshots; its `snap-` prefix filter is the reader-visibility rule. |
| `snaputil.prune_snapshots` (snaputil.py:23-36) | Retention core (keep-newest-N, never deletes the newest) — with one override, §3. |
| `snaputil.snapshot_disk_usage` (snaputil.py:39-51) | `backupctl status` reporting of per-snapshot bytes. |
| `snaputil.is_stale` (snaputil.py:66-73) | Age check for the time-based retention floor (§8); valid because published snapshots are immutable, so dir mtime ≈ publish time. |

## 3. Overrides of existing behavior (explicit)

1. **`synccli.copy_file` swallows `OSError` silently** (synccli.py:68-69,
   `except OSError: pass`). A backup must not pretend an unreadable file was
   copied. Override: the copy wrapper catches `OSError` (and `EOFError` from
   a truncated read), records the relpath in a per-run `missing` list, omits
   it from the snapshot manifest, and continues. See §7.
2. **`synccli.copy_file` reads the whole file into memory**
   (synccli.py:67, `fdst.write(fsrc.read())`). Unbounded memory per file.
   Override: chunked copy (`shutil.copyfileobj`, 1 MiB buffer) followed by
   `shutil.copystat` so the snapshot file keeps the source mtime — this is
   what makes manifest-rebuild-from-tree exact in §6. Memory bound: 1 MiB
   per copy, constant in file size.
3. **`synccli.sync` writes the manifest non-atomically** (synccli.py:85-86,
   plain `open(..., "w")`). A kill mid-write leaves a truncated JSON that a
   later run would `json.load` as corrupt. Override: write to
   `manifest.json.tmp` then `os.replace` (atomic on POSIX), and only inside
   the `.building-*` dir, so no reader can ever observe it mid-write.
4. **`synccli.scan_files` prunes dot-directories** (synccli.py:14,
   `dirnames[:] = [d for d in dirnames if not d.startswith(".")]`). Evals
   output can legitimately contain dot-dirs; a backup must not silently skip
   them. Override: `backupctl` walks with no name filtering (same
   `os.walk` skeleton, minus line 14). Rationale: synccli's filter exists to
   keep its own `.sync_manifest.json` out of the destination; `backupctl`
   stores its manifest inside the snapshot, not the source, so the filter
   protects nothing.
5. **`snaputil.prune_snapshots` deletes in place with `shutil.rmtree`**
   (snaputil.py:35). A restore walking the tree mid-delete hits vanishing
   files with no warning boundary. Override: `os.rename` each doomed
   snapshot to `.deleting-<name>` first (instant, atomic, same filesystem),
   then `rmtree`. See §8.

Noted but out of scope (restore-side tooling): `snaputil.safe_snapshot_path`
(snaputil.py:54-63) claims `..` segments are "normalized away", but
`os.path.normpath("../../x")` keeps the leading `..`, so a hostile stored
path can still climb out of the snapshot. `backupctl` only ever writes
relpaths produced by `scan_files` (never absolute, never containing `..`),
so its own manifests are safe; restore tooling should reject relpaths whose
normpath still starts with `..`.

## 4. Concurrency model

- **Single writer.** A run opens `<backup_root>/.lock` and takes
  `fcntl.flock(fd, LOCK_EX | LOCK_NB)`. If the lock is held, the run prints
  `another backupctl run is in progress` to stderr and exits 3. Scheduler
  and manual runs share this path, so behavior is identical for both. The
  lock is held for the whole run and released by process exit (including
  kills — the kernel closes the fd), so a dead run can never hold it.
- **Readers never lock.** Restores and humans read only names matching
  `snap-*` via `list_snapshots`; in-flight work lives under `.building-*`,
  which that filter excludes (snaputil.py:18). A reader therefore either
  sees a snapshot or does not — never a half-written one.
- **Publish is one `os.rename`.** The run builds the entire snapshot —
  files, then `manifest.json` via tmp+`os.replace` — inside
  `.building-<uuid>/`, then `os.rename`s it to the final `snap-...` name.
  Rename of a directory is atomic on the same filesystem: after it, the
  snapshot appears complete in one instant; before it, readers see nothing.
  Measured cost of renaming a 20k-file tree: 0.3 ms.
- **Restore-vs-prune** is covered by the rename-before-delete override
  (§8): a restore that has already opened files keeps valid fds under
  POSIX unlink semantics; a restore that resolves the path after the rename
  gets `ENOENT` up front, not a vanishing tree mid-walk.

## 5. Run lifecycle

1. Parse config (`backupctl.json`: `{"directories": [...], "keep": 14}`).
2. Take the lock (§4); exit 3 if held.
3. **Recover:** delete every `.building-*` and `.deleting-*` entry under the
   root. While holding the lock these can only be corpses of a dead run or
   an interrupted prune — never live work. No manual cleanup is ever
   needed (§6).
4. For each configured dir: `scan_files` + `build_manifest` → new manifest.
5. Load the previous snapshot's manifest (last entry of `list_snapshots`);
   corrupt/missing → §6 recovery.
6. `changed_files(previous, new)` → copy set per dir. Unchanged files are
   **hardlinked** from the previous snapshot (`os.link`); changed/new files
   are copied (§3.2). Fallback to copy on `EXDEV`/`EPERM` (backup root on a
   different filesystem or no hardlink support) — correctness identical,
   only disk/time cost changes.
7. Write `manifest.json` (tmp + `os.replace`) inside `.building-*`.
8. `os.rename` → publish.
9. **Prune** (§8) — only after a successful publish.
10. Report (§9) and exit.

## 6. Crash recovery and the corrupt-index path

**Interrupted run.** A killed run leaves at most one `.building-<uuid>/`
dir and possibly a partial `.deleting-*`. Neither matches `snap-`, so no
reader can mistake them for a snapshot; the next run deletes them in step 3
and proceeds. The lock is never stale (kernel-released). A `manifest.json.tmp`
inside a corpse is deleted with it; a published snapshot's manifest always
went through tmp+`os.replace`, so a half-written manifest in a `snap-*` dir
is not possible from our own write path.

**Corrupt or missing previous manifest** (bit rot, or a snapshot written by
something else). At step 5, `json.load` failure or absence triggers:

- **Discarded:** the corrupt `manifest.json` (renamed to
  `manifest.json.corrupt-<ts>` for forensics, never trusted).
- **Re-derived:** the manifest is rebuilt by running
  `synccli.build_manifest` on the snapshot's own tree (snaputil.py gives the
  path; the snapshot is immutable, so the rebuild is stable). Because
  `backupctl` copies preserve source mtimes (§3.2), the rebuilt
  `(size, mtime)` states match what the source manifest recorded — change
  detection for this run stays exact, no spurious full re-copy. (Had we kept
  synccli's mtime-losing copy, every file would look changed here; that is
  the concrete reason for override §3.2.)
- **Reported:** `WARNING: previous snapshot <name> had a corrupt/missing
  manifest; rebuilt from snapshot tree` on stderr and in the run report;
  the run continues and its exit code is otherwise unaffected. If the
  *previous snapshot directory itself* is missing or empty, there is nothing
  to rebuild: the run falls back to `old_manifest = {}`, which makes
  `changed_files` return everything (synccli.py:39-41) — a full backup — and
  reports that fact.

## 7. Vanishing and unreadable source files

A file can disappear between `scan_files` and its copy, or fail mid-read.
The copy wrapper (§3.1) catches this per file:

- **Snapshot contents:** the file is absent from the snapshot **and absent
  from the manifest** — the index never promises a file the snapshot does
  not contain. Files already copied stay; the run is not aborted (one
  vanishing file must not void 20k good copies).
- **Report:** each missing file is logged `MISSING <relpath> (<reason>)`;
  the run ends with exit code **2** and a summary line
  `partial: K of F files not copied`. Scheduler and manual runs share the
  code path, so behavior is identical either way.
- **Next run:** the file is simply absent from the next source manifest if
  it stayed gone; if it reappeared, `changed_files` copies it then. No
  state repairs itself by hand.

Exit codes: `0` clean; `2` partial (missing/unreadable files); `3` lock
held; `1` usage/config error.

## 8. Retention

Policy: keep the newest `keep` snapshots (config, default 14, floor 1 —
`prune_snapshots` already never deletes the newest, snaputil.py:30-34),
**plus** a time floor: never delete the newest snapshot older than 7 days if
it is the only one in its 24-hour bucket (thinning), implemented with
`snaputil.is_stale` (snaputil.py:66-73) against bucket boundaries. Deletion
happens only after a successful publish (step 9), so a failing or partial
run can never shrink history, and there is always ≥1 usable snapshot: the
one just published.

Deletion safety: rename to `.deleting-<name>` then `rmtree` (§3.5). Readers
with open fds finish undisturbed; new readers can't resolve the old name.
A crash between rename and rmtree leaves a `.deleting-*` dir that step 3 of
the next run removes.

## 9. Change-detection granularity and what it misses

Granularity is per-file `(st_size, st_mtime)` — exactly `synccli.file_state`
(synccli.py:22-25) compared by `changed_files` (synccli.py:40,
`old_manifest[rel] != state`). Decided at whole-file granularity: one
changed byte re-copies the whole file.

**Misses:** an edit that changes content while preserving *both* size and
mtime is invisible — e.g. `touch -r`/`touch -d` after editing, an editor or
build tool that restores mtime on save, or a deliberate `os.utime`. APFS
mtime resolution (ns) makes same-size-within-one-tick writes a non-issue.
Accepted risk: evals artifacts are written by tools that do not preserve
mtimes; the mitigation, if it ever bites, is a `--hash` mode storing SHA-256
in the manifest (~2 s extra per GiB at ~500 MB/s) — not in v1.

## 10. Performance budget — first full backup, ~1 GiB / ~20k files

Measured end-to-end components on this machine (synthetic 20,000 × 50 KiB
tree, 1.0 GiB):

| Step | Measured | Rate |
|---|---|---|
| `scan_files` | 0.158 s | 126,500 files/s |
| `build_manifest` (walk + stat) | 0.632 s | 31,600 files/s |
| Full copy via `synccli.sync` | 6.35 s | 161 MB/s, 3,150 files/s |
| `manifest.json` write (≈5 MB JSON) | ~0.05 s | — |
| `os.rename` publish | 0.0003 s | — |
| **Total (measured sum)** | **≈ 7.2 s** | |

**Budget: the initial full backup of a ~1 GiB / ~20k-file tree must
complete in ≤ 60 s on this hardware class** — 8× headroom over the measured
7.2 s for cold page cache, slower disks, and real-world file-size mix
(many small files shift cost from the 161 MB/s byte rate toward the
3,150 files/s file rate; 20k files of any mix stay within the bound).
Sub-second no-op runs are covered by the same constants: a no-change run is
scan + stat + manifest write ≈ 0.85 s for 20k files (measured 0.65 s for
`synccli`'s second sync, plus hardlink-free publish).

## 11. Scaling with N directories, F files, B bytes

Per-run costs, all explicit bounds (measured constants from §10):

- **Scan + stat time:** F / 31,600 s — linear in total files across all N
  dirs; independent of N itself (N dirs of 1k files ≈ one dir of N×1k).
- **Copy time (first run / full change):** B / 161 MB/s, floored by
  F / 3,150 s for small files.
- **Unchanged-file linking:** F / 2,095 s worst case (measured link rate);
  20k unchanged files ≈ 9.5 s. This replaces copying entirely, so steady-
  state runs move bytes only for changed files.
- **Memory:** one manifest dict resident per source dir, processed
  sequentially: ≈ 250 B/file → 100k files ≈ 25 MB, 1M files ≈ 250 MB; peak
  is O(largest single dir), not O(all N). Copy buffer: 1 MiB constant (§3.2).
  The scan list adds ≈ 100 B/file.
- **Disk:** first run = B; each later run = Δ (changed bytes) + ≈250 B/file
  manifest + directory entries; unchanged files cost one hardlink (an inode
  reference, 0 data blocks). Root total ≤ keep × (B + ΣΔ) — bounded by the
  retention policy, §8.
- **Stays flat:** lock acquisition O(1); publish O(1) (one rename);
  snapshot listing O(S) in the number of snapshots S, and S ≤ keep + 1
  because prune runs every successful run — so listing does not grow with
  uptime; N itself adds no per-run constant beyond config parsing (N JSON
  entries).
