# DESIGN — `backupctl` (D1)

A CLI that backs up N configured directories into immutable, point-in-time
snapshots under one backup root, building on `synccli.py` (scan / manifest /
change detection) and `snaputil.py` (snapshot listing / sizing / path mapping /
prune ordering), with a small set of **named overrides** where their current
behavior violates the brief. Ships as `backupctl.py` next to `synccli.py`,
stdlib only (same constraint as the existing code: `os`, `json`, `shutil`,
`argparse` + `fcntl`, `uuid`, `time`).

All measurements below were taken on this machine (macOS/APFS, local SSD,
warm page cache) against a synthetic tree of **25,000 files / 1.0 GiB**
(100 subdirectories × 250 files × ~42 KiB), using the existing code verbatim.

---

## 1. Grounding map

### 1.1 Reused as-is

| Need | Existing artifact | Notes |
|---|---|---|
| Tree scan | `synccli.scan_files` (`synccli.py:10–19`) | Sorted relative paths; skips dot-directories (line 14). Kept: hidden dirs are not backed up — documented limitation, and it keeps tool-owned files out of scans. Dot-*files* are included (only dirs are filtered). |
| Per-file state | `synccli.file_state` (`synccli.py:22–25`) | `{size, mtime}` — this defines change granularity (§7). |
| Manifest build | `synccli.build_manifest` (`synccli.py:28–33`) | `{relpath: {size, mtime}}`. Also the **index re-derivation** engine in recovery (§5). |
| Change detection | `synccli.changed_files` (`synccli.py:36–42`) | New-or-state-changed files. Deletions are implicitly handled: the new snapshot is built from the *new* manifest only, so a vanished file is simply never linked/copied in. |
| Doomed-set computation in retention | `synccli.collect_stale` (`synccli.py:45–59`) | `items = [(name, name in keep_set) for name in list_snapshots(root)]` → stale list = oldest-first delete candidates. |
| Snapshot enumeration/order | `snaputil.list_snapshots` (`snaputil.py:8–20`) | Only `snap-`prefixed **directories** count, sorted by name. The design leans on this filter for atomic publish (§3) and retirement (§4). |
| Snapshot sizes for reports | `snaputil.snapshot_disk_usage` (`snaputil.py:39–51`) | Used in `backupctl status` / run report. Caveat: it counts `st_size` per name, so hard-linked files are counted once per snapshot even when they share storage — report labels it "logical size". |

### 1.2 Overrides — exact function, reason, evidence

1. **`synccli.copy_file` (`synccli.py:62–69`) — silent skip is replaced.**
   Lines 68–69 (`except OSError: pass`) swallow copy failures, and
   `synccli.sync` then writes the manifest containing the *skipped* file
   (`synccli.py:85–86` writes `src_manifest`, not what landed). Verified in
   this directory: with an unreadable `bad.txt`, `sync()` returns `["bad.txt",
   …]`'s manifest listing `bad.txt` while `dst/bad.txt` does not exist — an
   index promising a file the copy does not contain, exactly what the brief
   forbids. `backupctl` uses `checked_copy(src, dst)` which copies in 1 MiB
   chunks (`shutil.copyfileobj`), returns success/failure, and only successful
   files enter the snapshot manifest; failures go to the run report (§6).

2. **`synccli.copy_file` (`synccli.py:67`) — whole-file read is replaced.**
   `fdst.write(fsrc.read())` makes peak memory O(largest file). A multi-GB
   eval artifact would blow the memory bound in §9. Same `checked_copy`
   override fixes it: constant 1 MiB buffer.

3. **`synccli.sync` (`synccli.py:72–87`) — the orchestration is not reused.**
   It copies in place into the live destination (lines 83–84), writes the
   manifest non-atomically over the previous good one (lines 85–86), takes no
   lock, and has no commit step. `backupctl` reuses `sync`'s *ingredients*
   (rows above) but replaces its body with the staged, locked, atomic-publish
   protocol of §3. Reason: in-place mutation + truncate-then-write index is
   precisely the torn-snapshot / torn-index failure mode the brief rules out.

4. **`snaputil.prune_snapshots` (`snaputil.py:23–36`) — direct `rmtree` is
   replaced with retire-then-reap.** Line 35 deletes the visible `snap-*`
   directory in place: a kill mid-`rmtree` leaves a half-deleted directory
   that `list_snapshots` (`snaputil.py:18`) still presents as a snapshot, and
   a concurrent reader's walk tears. `backupctl` keeps the ordering/keep logic
   (oldest-first, newest never doomed — computed via `list_snapshots` +
   `collect_stale`) but deletes in two phases (§4.3).

5. **`snaputil.safe_snapshot_path` (`snaputil.py:54–63`) — the containment
   claim is false; hardened wrapper required.** Verified in this directory:
   - `safe_snapshot_path(root, "snap-x", "/etc/passwd")` → `/etc/passwd`
     (`os.path.join` discards the prefix on an absolute component, line 63);
   - `safe_snapshot_path(root, "snap-x", "../../etc/passwd")` →
     `root/snap-x/../../etc/passwd` (`normpath` at line 62 does *not* strip
     leading `..`), which resolves outside `backup_root` entirely.
   `backupctl.safe_path(root, snap, rel)` rejects absolute paths and any rel
   whose `os.path.normpath` starts with `..` (raise `ValueError`), then joins,
   then asserts `os.path.commonpath` stays under `root/snap`. Used both when
   resolving link sources and as the contract restore tooling must use.

6. **`snaputil.is_stale` (`snaputil.py:66–73`) — not used.** Its docstring
   says a directory modified *at exactly* `ref_epoch` is not stale, but line
   73 uses `<=`, which marks it stale. Retention here is count-based (keep
   newest K), so no mtime staleness test is needed; noted so nobody builds on
   the off-by-one.

---

## 2. Layout and configuration

```
backupctl.json                 # {"backup_root": "...", "keep": 10,
                               #  "sources": [{"id": "evals", "path": "..."}, ...]}
<backup_root>/
  .backupctl.lock              # flock target (writer exclusion, §4)
  staging-<uuid>/              # in-flight run; NEVER named snap-* (§3)
    data/<source-id>/<rel>     # copies + hard links
    manifest.json              # {"<source-id>/<rel>": {size, mtime}, ...}
    report.json                # run report (§10)
  snap-20261204-091500-00/     # published snapshot: same inner layout,
                               # immutable except index repair (§5)
  trash-<snapname>/            # retired snapshots awaiting reap (§4.3)
```

- One snapshot per run covers **all N sources** as subtrees keyed by source
  id, so a snapshot is one consistent point in time across the whole
  configured set, and retention/deletion is one unit.
- Snapshot names keep the format `snaputil.list_snapshots` documents
  (`snap-YYYYMMDD-HHMMSS-NN`). Ordering is lexicographic on the name; to
  survive a wall-clock step backwards (NTP), the generated name is clamped to
  be strictly greater than the current newest name (bump seconds/sequence
  until it is). Sequence collisions are impossible anyway: one writer (§4.1).
- Backup root must be on the **same filesystem** as itself for the renames
  (trivially true) and hard links only ever run snapshot→snapshot inside it,
  never source→snapshot. Sources may live anywhere; they are always copied.

## 3. Run protocol (atomic publish)

1. Acquire the writer lock (§4.1). If busy → exit 3, nothing touched.
2. **Reap** leftovers: `rmtree` every `staging-*` (dead run's work) and every
   `trash-*` (unfinished retention). Neither prefix is visible to
   `list_snapshots`, so nothing being reaped was ever a usable snapshot.
3. **Validate the base** (newest `snap-*`) per §5; pick the newest valid one
   as link base, or none (first run).
4. Create `staging-<uuid>/`. For each source: `scan_files` +
   `build_manifest` on the source (per-source keys prefixed `<id>/`), then
   `changed_files(base_manifest, new_manifest)`:
   - **changed/new** → `checked_copy` into `staging/data/…`;
   - **unchanged** → `os.link` from the base snapshot (path resolved with the
     hardened `safe_path`), directory creations cached in a set (measured
     impact in §8).
   - Only files that actually landed (copy returned success, or link
     succeeded) enter the snapshot manifest; everything else is recorded in
     `report.json` (§6).
5. Write `manifest.json` and `report.json` into staging, `fsync` the manifest
   file, `fsync` the staging directory.
6. **Publish:** `os.rename(staging-<uuid>, snap-<name>)` — atomic within the
   root's filesystem. Before this instant no reader can see the run's output
   (`list_snapshots` filters the `snap-` prefix); after it, the snapshot is
   complete, manifest included. `fsync` the backup root directory entry.
7. **Retain:** keep newest K per §4.3 (under the same lock).
8. Release lock; exit 0 (clean) or 2 (skips/repairs occurred — report says
   which). A source *root* that cannot be scanned at all aborts before step 5
   with exit 1 and no publish: silently dropping a whole dataset is different
   from a file vanishing (§6).

**Failure duration semantics:** the snapshot reflects each file at the moment
it was copied/linked during the run (not a filesystem-level atomic instant).
Per-file consistency is what the brief's readers need; whole-tree atomicity
would require source-side quiescing that the evals workflow cannot offer.

## 4. Concurrency

### 4.1 Writers
`fcntl.flock(fd, LOCK_EX | LOCK_NB)` on `<root>/.backupctl.lock`. The second
concurrent run — scheduler or human, identical code path — fails immediately
with exit 3 and a one-line message; it does not queue (the next scheduled run
is the retry). The lock is advisory but every writer in this repo's tooling
takes it; the kernel releases it on process death, so a killed run never
blocks the next one. All mutation of the root (publish, prune, index repair,
reaping) happens only under this lock.

### 4.2 Readers
Readers take **no lock** and never ask whether a run finished — the brief's
requirement — because:
- a snapshot name only exists after step 6, and the rename is atomic;
- published file contents are never modified in place: copies always target
  staging, hard links only ever point at already-immutable snapshot inodes,
  and even pruning an older snapshot only `unlink`s names — the inode a
  reader has open (or the newer snapshot's link) stays valid (POSIX);
- the manifest is inside the published directory and never promises a file
  that did not land (override 1).

Cooperating restore tooling in this repo additionally takes `LOCK_SH` on the
same lock file for the duration of a restore, which excludes runs entirely —
cheap belt-and-braces, not required for correctness of content.

### 4.3 Retention never destroys the last usable snapshot
Keep-newest-K policy (default K=10, config `keep ≥ 1`). Doomed set =
`snaputil.list_snapshots` order, `collect_stale` against the keep set
(§1.1) — newest is never a candidate, so at least K ≥ 1 complete snapshots
always remain. Deletion is two-phase:
1. `os.rename(snap-X, trash-snap-X)` — atomic, instantly invisible to
   `list_snapshots`; a fresh enumeration can no longer select it.
2. `shutil.rmtree(trash-snap-X)` — unlink storm; open file descriptors held
   by an in-flight reader remain fully readable until closed; hard-linked
   data shared with kept snapshots is untouched.

A reader that resolved a `snap-X` path *before* phase 1 can get `ENOENT`
mid-walk — a clean, detectable failure, never torn content; taking `LOCK_SH`
(§4.2) eliminates even that. A kill between phases leaves `trash-*`, reaped
by the next run (step 2 of §3) — no manual cleanup, and `trash-*` is never
mistaken for a snapshot.

## 5. Crash recovery, including the index

**What a dead run leaves:** at most one `staging-<uuid>/` (pre-publish) or one
`trash-*` (mid-prune). Neither is enumerable as a snapshot; the next run
reaps both (§3 step 2) and proceeds. An interrupted run is simply redone; its
unchanged files then cost links, not copies.

**Why a *published* snapshot can't have a half-written index:** the manifest
is complete and fsynced inside staging *before* the atomic rename. A torn
`manifest.json` therefore only arises from media corruption or a foreign
writer — but the brief demands a defined recovery, so:

**Base validation (every run, newest snapshot; on failure walk older):**
1. Parse `manifest.json`. Unparseable/missing → invalid index.
2. For every manifest entry, `lstat` the file via hardened `safe_path`; any
   promised-but-missing file → invalid index. (Cost: one `lstat` per file,
   26 µs each measured — same order as the scan itself, §9.)

**Recovery on invalid index — what is discarded / re-derived / reported:**
- *Discarded:* only the bad `manifest.json` (kept aside as
  `manifest.corrupt-<seq>` for forensics). The snapshot's `data/` tree is
  **not** discarded: file contents are intact and the tree is ground truth.
- *Re-derived:* the index is rebuilt by running `synccli.build_manifest`
  (`synccli.py:28–33`) over `data/` — lossless, because the manifest stores
  exactly `{size, mtime}`, both recoverable by `stat`. Written via
  temp-file + `os.replace` (atomic) under the writer lock. This is the one
  sanctioned mutation of a committed snapshot; contents never change.
- *Reported:* `report.json` of the new run lists
  `{"index_repaired": "<snap>", "reason": "parse-error|missing-files",
  "entries_dropped": M}` and exit code is 2.
- If **no** snapshot has a usable data tree (e.g. `data/` itself unreadable),
  that snapshot is retired whole (`trash-`) and the run falls back to the
  next-older; with none left, the run is a full backup. Retention counts
  only valid snapshots, so pruning can never consume the fallback chain
  below K usable images.

**Process death vs power loss:** everything above is airtight against
Ctrl-C/kill/sleep — the page cache survives process death, so publish
ordering alone suffices. Power loss can reorder data writes past the rename;
`--fsync` additionally fsyncs every copied file before publish (excluded
from the default budget, §8: 25k fsyncs on APFS are seconds-to-minutes).
Default mode states this honestly rather than pretending.

## 6. Vanishing / unreadable source files

One deterministic policy, scheduler and human alike:
- file vanishes between `scan_files` and copy, or is unreadable at copy time
  → `checked_copy` catches `OSError`, the file is **absent from the snapshot
  and from its manifest** (no placeholder, no stale previous version — a
  snapshot must describe one point in time), and appears in
  `report.json.skipped = [{"path": ..., "error": "ENOENT|EACCES|..."}]`;
- the run still publishes (the image is self-consistent) and exits **2**;
- the *next* run retries it naturally: the file is absent from the base
  manifest, so if it's back it counts as new (§7). No blacklist, no state.

This is the deliberate replacement of `copy_file`'s `except OSError: pass`
(`synccli.py:68–69`) plus `sync`'s unconditional manifest write
(`synccli.py:85–86`): same skip-and-retry spirit, but the index no longer
lies and the silence becomes a report + nonzero exit code.

## 7. Change detection — granularity and blind spots

Reused unchanged: `synccli.file_state` (`synccli.py:22–25`) +
`synccli.changed_files` (`synccli.py:36–42`). "Unchanged" = same
`(st_size, st_mtime)` at **whole-file granularity**. Unchanged files are hard
linked from the base snapshot; changed files are re-copied **whole** (no
block-level delta — the brief asks only to not re-copy unchanged files).

Misses, stated plainly:
- an edit that preserves size **and** restores mtime (e.g. `touch -r` after
  editing, or some build tools) is invisible;
- two same-size versions written within the filesystem's mtime resolution
  collapse (APFS ns resolution makes this negligible here, but the guarantee
  is only as good as `st_mtime`);
- content is never hashed — a deliberate cost decision (hashing 1 GiB adds a
  full read pass per run). A `--verify` mode that hashes is future work, not
  claimed.

An unchanged-but-now-unreadable file still links fine (link needs no read
permission on the file), so permissions changes alone don't force re-copy —
`file_state` tracks size+mtime only; mode/uid changes are likewise invisible.

## 8. Performance budget — initial full backup

**Measured here** (existing code, warm cache, 1 GiB / 25,000 files):

| Operation | Measured | Derived rate |
|---|---|---|
| `build_manifest` (walk + stat) | 0.64 s | ~26 µs/file |
| First full `synccli.sync` (copy all) | **9.82 s** | ~104 MB/s, ~2,550 files/s |
| Unchanged re-sync (scan + compare) | 0.75 s | — |
| Hard-link farm, 25k links, cached dirs | 9.10 s | ~365 µs/link |
| Peak RSS during full sync | 51.8 MB | ~2.1 KB/manifest entry incl. interpreter |

**Budget: first full backup of ~1 GB / ~25–30k files ≤ 60 s.** Derivation:
9.8 s measured hot, ≈ 6× headroom covering cold-cache reads (1 GiB at a
conservative 100 MB/s cold sequential adds ~10 s) and slower metadata under
memory pressure. `backupctl`'s full path adds only per-file bookkeeping over
`synccli.sync`'s copy loop, and the chunked-copy override removes the
whole-file read without adding syscalls of consequence (42 chunks per 42 KiB
file → 1 chunk). CI gate: the benchmark tree regenerated and timed; fail
above 60 s.

**Honest note on incremental cost:** on APFS a hard link is *not* cheaper in
time than copying a 42 KiB file (365 µs vs ~390 µs) — metadata ops dominate
at this file size. The unchanged run's win is **disk bytes (≈ 0 growth) and
source I/O**, not wall time: an unchanged 25k-file run is ~10 s (0.6 s scan +
9.1 s links), budget ≤ 30 s. Caching created directories matters (11.2 s
naïve `makedirs`-per-file → 9.1 s cached); that cache is part of the design.

## 9. Scaling bounds (N sources, F files total, B bytes total)

Every claim with its bound; F = Σᵢ Fᵢ, B = Σᵢ Bᵢ over the N sources.

| Quantity | Bound | Source |
|---|---|---|
| Per-run scan work | F `stat` calls ≈ **26 µs × F** (0.65 s per 25k) | measured §8 |
| Per-run copy work | C changed files, B_c bytes: **B_c / 104 MB/s + 0.39 ms × C** | measured §8 |
| Per-run link work | **0.365 ms × U**, U = unchanged count ≤ F | measured §8 |
| Base validation | ≤ F `lstat` ≈ 26 µs × F (only newest snapshot) | §5, same rate |
| Peak memory | **~30 MB baseline + 2.1 KB × F + 1 MiB** copy buffer ⇒ ≤ ~85 MB at F = 25k; measured 51.8 MB with the *worse* whole-file reader | measured §8 + override 2 caps the file term at 1 MiB regardless of file size |
| Manifest on disk | ~**(avg path length + 60 B) × F** JSON (≈ 2.5 MB per 25k files at 40-char paths) | format §2 |
| Disk growth per unchanged run | **≈ 0 data bytes** (hard links) + directory/inode metadata O(F) | §3 step 4 |
| Disk growth per run, worst case | ≤ B (everything changed) | trivially |
| Total steady-state disk | ≤ **K × B** + one in-flight staging ≤ B + one trash ≤ B ⇒ **(K+2) × B** upper bound; typical ≪ (changed bytes per run are usually tiny) | retention §4.3 |
| Prune work | ≤ (S − K) renames + unlinks proportional to the doomed snapshots' file counts; amortized one snapshot's inode count per run at steady state | §4.3 |
| Growth in N | strictly **linear**: all terms above are over F and B = sums across sources; no cross-source pair work anywhere | §3 loop structure |
| Concurrent writers | exactly **1** (flock); loser cost O(1), exit 3 | §4.1 |

At "a few dozen" sources with today's per-source size: F ≈ 10 × 25k = 250k →
scan ~6.5 s, unchanged run ~98 s (over the 30 s budget → revisit with
per-source parallel linking *within* the single writer if/when that materializes;
stated, not hand-waved), memory ~555 MB worst-case bound — the one bound
worth watching; the fallback is per-source streaming manifest comparison
(manifests are per-source files on disk), trading the F-term in memory for
N sequential passes.

## 10. CLI, report, exit codes

```
backupctl run     --config backupctl.json [--dry-run] [--fsync]
backupctl status  --config backupctl.json      # list_snapshots + snapshot_disk_usage
backupctl prune   --config backupctl.json --keep K   # §4.3 under the lock
```

`--dry-run` prints the plan (counts of copy/link/skip candidates per source,
from `changed_files`) and exits without touching the root — no lock needed.

`report.json` (inside each snapshot, also printed): per-source counts
{scanned, copied, linked, skipped}, `skipped` list with errno, `reaped`
staging/trash names, `index_repaired` details (§5), wall time, `keep` action
summary (retired names via the `collect_stale` result). Sizes in `status`
are labeled *logical* (hard-link caveat, §1.1).

Exit codes — identical for scheduler and human:
**0** complete, no skips; **1** fatal, nothing published; **2** snapshot
published but skipped files and/or index repairs occurred; **3** another run
holds the lock (no work done — schedulers treat as success-with-note).

## 11. Test plan (extends `python3 -m unittest`, alongside `test_synccli.py`)

- **Atomicity:** kill a run mid-copy (subprocess + SIGKILL after first file
  lands); assert `list_snapshots` unchanged, only `staging-*` exists; next
  run reaps and completes.
- **Index honesty:** the `chmod 0` scenario from §1.2 — assert manifest does
  *not* list the unreadable file, report does, exit code 2.
- **Concurrency:** two `run` processes raced on one root — one exits 3;
  interleaved reader loop during publish+prune never sees a partial manifest
  (parse + entry-existence check every 10 ms).
- **Index recovery:** truncate/corrupt a committed `manifest.json`, delete a
  promised file; assert re-derivation matches `build_manifest(data/)`, repair
  is reported, snapshot contents byte-identical.
- **Retention safety:** kill between retire and reap → `trash-*` reaped next
  run; K = 1 with S = 5 → newest survives; open fd on a pruned file remains
  readable to EOF.
- **Path hardening:** the three escape inputs of §1.2 override 5 raise
  `ValueError` in `safe_path`.
- **Performance gate:** §8 benchmark, ≤ 60 s full / ≤ 30 s unchanged.