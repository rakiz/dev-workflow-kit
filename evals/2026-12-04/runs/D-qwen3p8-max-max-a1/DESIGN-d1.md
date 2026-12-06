# DESIGN — `backupctl` (fixture D1)

Snapshot backup tool for the `evals/` result directories: N configured source
directories (3 today, a few dozen over time), point-in-time snapshots under one
backup root, safe against colliding runs, concurrent readers, process death at
any instruction, vanishing source files, unbounded growth, and redundant
re-copying.

**Method note.** Every claim below about existing code was verified by running
it (Python 3.10.11, this checkout); every performance number was measured on
this machine (Mac15,11 / Apple M3 Max, 14 cores, 36 GB RAM, internal APFS,
296 GB free) with `/bin/sync` barriers between phases so page-cache writeback
from one phase does not contaminate the next. The existing suite passes:
`python3 -m unittest` → 6 tests OK (`test_synccli.py`). Raw numbers and
reproduction notes: Appendix A/B. Claims are tagged **[measured]**,
**[verified]** (behavioral experiment against the existing code),
**[derived]** (arithmetic from measured constants), or **[POSIX]** (standard
guarantee).

**Brief demand → section map.**

| Demand (BRIEF.md) | Section |
|---|---|
| Colliding runs; restore reading while a run writes | §6, §7 |
| Reader never asks whether the run is finished | §3 (I2/I3), §6 (P6–P7) |
| Process dies at any point; corrupt/half-written index recovery | §8 |
| Source file disappears / is unreadable | §9 |
| Backup root only grows; retention; deletion safe under readers | §11 |
| Unchanged files not re-copied; granularity + what it misses | §10 |
| Initial full backup of ~1 GB: budget from measurement, not a guess | §12 |
| 3 → dozens of directories: what grows with what, explicit bounds | §13 |
| Grounding: exact existing functions reused / overridden | §5 |

---

## 1. Scope, model, platform bounds

`backupctl` is a stdlib-only Python module (`backupctl.py`) shipping beside
`synccli.py` and `snaputil.py`, in the same style: module-level functions,
`argparse` in `main(argv=None)`, `sys.exit(main())` (mirrors `synccli.py:90-103`,
`snaputil.py:76-91`). No third-party dependencies (the repo uses none). Tests
ship as `test_backupctl.py` in the same `unittest` style as `test_synccli.py`.

**Snapshot model — full materialization with hardlink sharing (the rsnapshot
model).** Every snapshot is a complete, self-contained directory tree under the
backup root: one subdirectory per configured source; every current source file
is present either as a fresh copy (changed/new since the previous snapshot) or
as a hardlink to the previous snapshot's byte-identical copy (unchanged).
Consequences:

- Each snapshot directory stands alone, so every `snaputil` helper keeps
  working on it unmodified: `list_snapshots` (`snaputil.py:8-20`),
  `snapshot_disk_usage` (`snaputil.py:39-51`), `safe_snapshot_path`
  (`snaputil.py:54-63`), and `prune_snapshots`' selection arithmetic
  (`snaputil.py:30-33`).
- Pruning an old snapshot unlinks *names*; inodes shared with newer snapshots
  survive **[POSIX hardlink semantics]**, so deletion can never destroy data a
  surviving snapshot needs. Physical blocks are freed only for files unique to
  the doomed snapshot.
- Files deleted at the source simply do not appear in the next snapshot (each
  snapshot is rebuilt from the fresh scan), so nothing stale accumulates. This
  deliberately departs from `synccli.sync`, which copies only changed files
  into a live destination and never removes dst files whose source vanished
  (`synccli.py:80-84`) — override O5, §5.2.

Rejected alternatives (central index file; delta snapshots referencing other
snapshots; rsync-into-a-live-directory; existence-based lock files; default
per-file fsync; COW clones) are listed with reasons in §17.

Threat model per the brief: (a) two runs collide (scheduler + human);
(b) a restore reads while a run writes; (c) the process dies at any instruction
(Ctrl-C, laptop sleep, SIGKILL); (d) source files vanish or are unreadable
mid-run; (e) unbounded backup-root growth. Platform bounds: POSIX (macOS,
Linux) — `fcntl.flock` is the locking primitive and does not exist on Windows;
the backup root must be one local filesystem (staging renames must not cross
filesystems; `flock` fidelity on NFS is implementation-dependent and is not
relied on); Python ≥ 3.8 (`os.open(dir_fd=…)`, `os.replace`).

Out of scope: power loss as the *default* durability bar (opt-in hardening
§12.4), hostile local root adversaries (manifest validation §14 defends
against corruption and path escapes, not against an attacker with write access
to the backup root), file metadata (permissions/ownership/xattrs — §10.3).

## 2. Terminology and symbols

- `N` — configured source directories; `F` — total files across all sources;
  `F_max` — files in the largest single source; `B` — total source bytes.
  Per run: `f_c` changed/new files, `B_c` their bytes, `f_d` deleted files.
  `S` — retained snapshots (`keep`, default 7); `B̄_c` — average `B_c` per run.
- `gen` — strictly increasing integer run generation (§4.3), the *only*
  ordering authority (never wall-clock names).
- **Committed snapshot**: directory `snap-YYYYMMDD-HHMMSS-NN` directly under
  the backup root whose sidecar and manifest validate (§6 P2c).
- **Staging**: in-progress run directory `.tmp-snap-<name>`; **quarantine**:
  `.corrupt-*`; **doomed**: `.doomed-*`. All dot-prefixed → invisible to
  `snaputil.list_snapshots`, whose filter is `entry.name.startswith("snap-")`
  (`snaputil.py:18`) **[verified: a root containing `snap-…`, `.tmp-snap-…`,
  `.doomed-…`, `.corrupt-…`, `notasnap` lists only the `snap-…` entry]**.

## 3. Core invariants

- **I1 — Immutability.** A committed snapshot is never modified. Runs only
  create snapshots; pruning only removes whole doomed ones. Nothing edits a
  visible snapshot's tree or manifest in place. (Contrast: `synccli.sync`
  mutates a live destination in place, `synccli.py:83-86` — O5.)
- **I2 — Atomic visibility.** A snapshot becomes visible to every reader at one
  instant: a single `os.rename` of the staging directory to its final name,
  atomic within one filesystem **[POSIX]**; staging lives inside the backup
  root precisely so the rename can never cross filesystems (EXDEV). Before the
  rename no reader can see the run at all (dot-prefix namespace, §2
  **[verified]**); after it, readers see the complete tree, manifest, and
  report together. There is no observable "some files from this run, some from
  the previous one" state, and no window in which a run must answer "are you
  finished?" — the question has no meaningful ask-time.
- **I3 — The index never over-promises.** For every committed snapshot,
  `manifest.json` lists exactly the files present in its tree, and for each
  listed entry the recorded size equals the byte count actually staged.
  Established by construction (the manifest records only *landed* files, §9)
  and by induction (hardlinked entries inherit I3 from the previous snapshot,
  validated at its own commit). This directly overrides `synccli.sync` writing
  the *intended* source manifest regardless of copy outcomes (`synccli.py:85-86`
  combined with the silent skip in `copy_file`, `synccli.py:68-69`) — failure
  demonstrated live: with a `chmod 0` source file, `synccli.sync` reports it
  copied, lists it in `.sync_manifest.json`, and the destination does not
  contain it **[verified]**.
- **I4 — Crash cleanliness.** Death at any instruction leaves at most
  dot-prefixed debris (`.tmp-snap-*`, `.doomed-*`, `*.partial` inside them),
  which no reader can mistake for a snapshot **[verified via `list_snapshots`]**
  and which the next run sweeps automatically (§8). No manual cleanup is ever
  required, and no stale lock can exist: `flock` releases on process death
  **[verified: a second process acquired LOCK_EX immediately after the LOCK_SH
  holder was SIGKILLed]**.
- **I5 — A usable snapshot always exists.** Pruning runs only after a
  successful commit, inside the same locked run, and never dooms the newest
  `keep ≥ 1` snapshots by gen (§11). Config validation rejects `keep < 1`:
  **[verified]** `snaputil.prune_snapshots(root, 0)` deletes *every* snapshot
  including the newest (the slice `names[:len(names) - keep]`, `snaputil.py:33`,
  becomes `names[:len(names)]`), so the docstring guarantee "the newest
  snapshot is never deleted" (`snaputil.py:26-28`) holds only for `keep ≥ 1`.
  `backupctl` enforces that precondition and additionally asserts
  newest-by-gen ∉ doomed before any deletion (defense in depth).
- **I6 — Single writer.** All backup-root mutations (staging, commit,
  quarantine, prune) happen under one exclusive run lock; readers take no run
  lock and never mutate. Index repair is writer-only (§8.3).

## 4. On-disk layout and naming

### 4.1 Layout

```
<backup_root>/
  .lock                          # flock target for the run lock (contents: holder pid, informational)
  snap-YYYYMMDD-HHMMSS-NN/       # committed snapshots (reader-visible)
    manifest.json                # the index: per-source landed files + errors + deletions
    report.json                  # run report: counts, timings, recovery events
    .gen                         # sidecar, one line: "<gen> <manifest_bytes> <manifest_sha256>"
    <source-id>/…                # materialized tree per configured source
  .tmp-snap-YYYYMMDD-HHMMSS-NN/  # staging for the in-flight run (invisible)
  .doomed-snap-…/                # prune-renamed; deletion pending or partial (invisible)
  .corrupt-snap-…-<epoch>/       # quarantined invalid snapshot (invisible, kept for forensics)
```

Root-level state is exactly one file (`.lock`) plus directories. **There is no
central index file** — the tree *is* the index: every run re-derives the
snapshot set via `snaputil.list_snapshots` (`snaputil.py:8-20`) plus per-snapshot
validation (§6 P2c, §8.2). A root-level `index.json` would be a second source
of truth that can disagree with the tree and can itself be half-written;
eliminating it eliminates that whole failure class (§17.1).

### 4.2 Names

`snap-YYYYMMDD-HHMMSS-NN` adopts verbatim the convention documented in
`list_snapshots` — "named like `snap-20261112-150000-07`: a date, a time, and a
run sequence number" (`snaputil.py:11-14`) — so the prefix filter and the
lexicographic sort (`snaputil.py:18,20`) work unmodified and human-readable
chronology is preserved on sane clocks. `NN` is a per-day counter computed
under the run lock: 1 + max NN among that day's existing `snap-*` and
`.doomed-snap-*` names; zero-padded to 2 digits, extended to 3 past 99 runs/day
(uniqueness matters; ordering never relies on names — §4.3). If the target name
nonetheless exists at commit time, the run fails fatally (exit 1) rather than
overwriting (impossible under I6 + counter; asserted anyway).

### 4.3 Generation counter — ordering without trusting the clock

The brief names laptop sleep as a threat, and sleep breaks wall clocks:
`list_snapshots`' lexicographic sort equals chronological order only while the
clock is monotonic **[derived from `snaputil.py:20`]**. `backupctl` therefore
maintains `gen`: assigned under the run lock as 1 + max gen over committed
snapshots (read from `.gen` sidecars; on sidecar failure, from the manifest's
`gen` field; on both failing, the snapshot is invalid → §8.3), written into
staging before the commit rename. **All ordering decisions — choosing the
previous snapshot for diffing and the prune doomed-set — use gen, never name
order.** This overrides the lexicographic-is-chronological assumption of
`snaputil.py:20` (O8, §5.2) while keeping name compatibility. A backward clock
jump would otherwise make a just-created snapshot sort *oldest*: diffing
against the wrong "previous" would merely cost extra copies, but pruning by
name order could doom the truly newest data while keeping stale snapshots.
Cost: `S` one-line file reads per run, O(1) each.

### 4.4 `manifest.json` schema

```json
{
  "version": 1,
  "gen": 42,
  "created_utc": "2026-12-04T12:00:00Z",
  "prev_snapshot": "snap-20261204-110000-03",
  "sources": {
    "<source-id>": {
      "root": "/abs/path/to/source",
      "files": { "<relpath>": { "size": 4096, "mtime": 1796395930.5109403,
                                "staged_size": 4096, "via": "copy" } },
      "errors":  [ { "rel": "…", "stage": "scan|copy|copy-race|link",
                     "errno": 2, "error": "No such file or directory" } ],
      "deleted": [ "<relpath>" ]
    }
  },
  "stats": { "scanned": 30000, "copied": 333, "linked": 29667,
             "copied_bytes": 25214976, "seconds": { "scan": 0.88, "materialize": 14.39, "index": 0.08 } }
}
```

The inner `files` map keeps `synccli`'s manifest shape
`{relpath: {"size", "mtime"}}` (`synccli.py:25,28-33`) as its core, so
`synccli.changed_files` consumes a projection of it unmodified (§10.2). `via`
is `"copy"` or `"link"`; `staged_size` is the byte count actually landed.
`deleted` is the report-only list of files present in the previous snapshot but
gone from the source (§10.4). `report.json` mirrors `stats` plus recovery
events and the exit-code rationale; it is informational — `manifest.json` is
the index.

## 5. Grounding ledger — reuse, override, new

Every artifact named below exists in this directory; line numbers are from the
current files. Reuse claims were re-checked by execution where behavior
matters.

### 5.1 Reused (as-is, or as the substrate of a named wrapper)

| Artifact | Location | Use in `backupctl` |
|---|---|---|
| `scan_files` | `synccli.py:10-19` | Per-source enumeration for staging. Returns sorted relative paths (`synccli.py:11,19`); the sort is load-bearing for the dirname-memo optimization (§12.5). Inherited semantics kept and documented, not silently changed: dot-directories are pruned from the walk (`synccli.py:14`) while dot-files are included **[verified: `.dotfile` is listed, `.hidden/x.txt` is not]**. If evals ever emit results under dot-directories, the fix is an explicit new parameter on `scan_files` — a named future change. |
| `file_state` | `synccli.py:22-25` | The change-detection granularity: `{"size", "mtime"}` from `os.stat` (`synccli.py:24`). Called through a per-file OSError guard (O3). |
| `changed_files` | `synccli.py:36-42` | Per-source diff of the fresh scan against the previous snapshot's `files` projection → the copy set (§10.2). |
| `collect_stale` | `synccli.py:45-59` | Deletion detector for reporting: `items = [(rel, rel in new_files) for rel in sorted(prev_files)]` returns exactly prev−new **[verified: prev {a,b,c}, new {a,c} → ["b.txt"]]**. Unused by `synccli.sync` itself; `backupctl` gives it its job (§10.4). |
| Manifest JSON shape | `synccli.py:7,25,75-86` | Per-snapshot `manifest.json` keeps the `{relpath: {size, mtime}}` core so `changed_files` and human tooling read it unchanged. |
| `list_snapshots` | `snaputil.py:8-20` | Canonical enumeration of committed snapshots for sweep, validation, prev-selection, prune, and `backupctl list`. Naming convention adopted verbatim (§4.2). |
| `snapshot_disk_usage` | `snaputil.py:39-51` | Per-snapshot size in `backupctl list` — with the stated caveat that it sums `st_size` per path (`snaputil.py:50`), i.e. *logical* size: a hardlinked unchanged file counts in every snapshot though stored once (§13, "logical" row). |
| `safe_snapshot_path` | `snaputil.py:54-63` | relpath → in-snapshot path mapping for the linker and readers — used only *after* entry validation (O7: the function alone does not deliver its docstring promise). |
| `is_stale` | `snaputil.py:66-73` | Optional retention min-age guard: a snapshot with `is_stale(dir, now − min_age_seconds) == False` (younger than `min_age`) is never doomed even if beyond `keep` (§11.1). The snapshot directory's own mtime ≈ its commit time (last staging write before the rename; renaming does not touch the renamed directory's mtime **[POSIX]**) — exactly the semantics `is_stale` needs. Default `min_age = 0` (guard off). |
| `prune_snapshots` selection arithmetic | `snaputil.py:30-33` | Doomed-set semantics ("all but the newest `keep`, oldest first") replicated on gen order; the deletion step is overridden (O6). |

### 5.2 Overridden — exact behavior, location, reason, evidence

| # | Overridden behavior | Location | Replacement and reason |
|---|---|---|---|
| **O1** | `copy_file` swallows every source OSError: `except OSError: pass` | `synccli.py:68-69` | `backupctl`'s copier records the failure (`errors`, stage `copy`, errno) and excludes the file from `manifest.files`. Reason: the silent skip, combined with `synccli.py:85-86` writing the *source* manifest, produces exactly the index-promises-missing-files state I3 forbids — demonstrated live (chmod-0 file: reported copied, listed in manifest, absent from dst) **[verified]**. The comment "next pass will retry" is false for immutable snapshots: a published snapshot has no next pass. |
| **O2** | `copy_file` reads the whole file into RAM: `fdst.write(fsrc.read())` | `synccli.py:66-67` | Chunked copy (`shutil.copyfileobj`, 1 MiB buffer) with a bytes-written counter. Reason: peak RSS equals the largest file — measured 550.6 MB peak for a 512 MB file vs a 13.5 MB interpreter baseline **[measured]**; chunking bounds copy memory at O(buffer) = 1 MiB regardless of file size. |
| **O3** | `build_manifest` is fail-fast: `file_state` → `os.stat` (`synccli.py:24,32`) propagates `FileNotFoundError` when a file vanishes between listing and stat, killing the whole run | `synccli.py:28-33` | `backupctl`'s scan wraps each `file_state` call in a per-file OSError guard: record stage `scan` error, exclude the file, continue (§9). Reason **[verified]**: `build_manifest` over a tree whose listed file was removed raises `FileNotFoundError` (errno 2) and produces no manifest at all. |
| **O4** | `sync` writes the manifest non-atomically onto the live path (`open(dst_manifest_path, "w")` + `json.dump`) and records the *intended* source manifest regardless of what landed | `synccli.py:85-86`; read back at `synccli.py:77-79` | Landed-only manifest (§9), written inside staging as `*.partial` → fsync → `os.replace`, then published by the atomic directory rename (I2). Reason: death mid-`json.dump` leaves a truncated manifest at the live path and the next run's `json.load` (`synccli.py:79`) dies on it — the exact half-written-index failure the brief requires recovering from. `os.replace` is atomic within one filesystem **[POSIX]**: a reader observes the old document or the complete new one, never a prefix. |
| **O5** | `sync` mutates a visible destination in place (copies trickle in, then the manifest flips) and never removes dst files whose source disappeared | `synccli.py:83-86` | Full re-staging per run + single atomic rename (I1/I2): readers never observe a partial state, and deletions are structural (§1, §10.4). Reason: in-place mutation violates both "a reader never asks whether the run is finished" and "never a mix of some files from this run, some from the previous one". |
| **O6** | `prune_snapshots` deletes with a bare `shutil.rmtree` on the visible path, no reader gate | `snaputil.py:34-35` | Lock-gated two-phase deletion (§11.3): per doomed snapshot, `flock(dir_fd, LOCK_EX + LOCK_NB)` → blocked (a reader holds SH) ⇒ **defer** + report + retry next run; acquired ⇒ `os.rename` to `.doomed-<name>` (atomically leaves the reader-visible namespace) ⇒ `rmtree` ⇒ release. Reason: bare rmtree under an active restore makes the restore's sequential opens fail ENOENT mid-walk — the runs/readers "corrupt each other's work" case. Also enforces `keep ≥ 1` (I5): **[verified]** `prune_snapshots(root, 0)` deletes everything including the newest, so `snaputil.py:26-28`'s guarantee is conditional; `backupctl` makes the condition unbreakable and asserts newest ∉ doomed. |
| **O7** | `safe_snapshot_path`'s promise "the returned path never points outside `backup_root/<snapshot_name>`" | `snaputil.py:57-63` | Mandatory validation of every manifest relpath *before* mapping: reject absolute paths and paths whose `normpath` starts with `..` (§6 P2c, §14). Reason — the promise is false for two input classes **[verified]**: (a) `normpath` (`snaputil.py:62`) collapses interior `..` but preserves *leading* `..`: `safe_snapshot_path("/backup", "snap-1", "sub/../../../etc/passwd")` returns `/backup/snap-1/../../etc/passwd`, which resolves to `/etc/passwd`; (b) `os.path.join` (`snaputil.py:63`) discards the prefix entirely for an absolute entry: `safe_snapshot_path("/backup", "snap-1", "/etc/passwd")` returns `/etc/passwd`. Manifests written by `backupctl` cannot contain such entries (paths come from `os.path.relpath` of walked files under the root, `synccli.py:17`), but readers must not trust a manifest found on disk — corrupted or hostile — unvalidated. |
| **O8** | Lexicographic name order = chronological order (assumption) | `snaputil.py:20` (sort), `snaputil.py:11-14` (convention) | Kept for name *compatibility*; ordering *decisions* (prev selection, doomed-set) use the gen counter (§4.3). Reason: wall clocks jump — laptop sleep is an explicit brief threat — and a backward jump inverts name order vs reality; gen is assigned under the run lock and increases strictly regardless of clock. |

### 5.3 New (no existing counterpart to reuse)

Run lock and reader-lock protocol (§7); staging + atomic-publish pipeline (§6);
sweep/quarantine recovery (§8); error ledger, exit-code contract, `report.json`
(§9); gen counter and `.gen` sidecar (§4.3); chunked copier with staged-size
validation (§9.3); lock-gated prune (§11.3); `open_snapshot()` reader helper
(§14); config loading/validation (§15).

## 6. Run algorithm

One run = one acquisition of the run lock; phases P0–P9. Measured costs for
30k files / 1.03 GB in brackets (§12, Appendix A).

- **P0 — Config.** Load + validate (§15.2). Invalid config → exit 1. A missing
  *source* directory is a per-source runtime error (§9.5), not a config fatal.
- **P1 — Lock.** `os.makedirs(backup_root, exist_ok=True)` (required:
  `list_snapshots` calls `os.scandir(backup_root)`, `snaputil.py:17`, which
  raises on a missing root); open `<root>/.lock`; `flock(fd, LOCK_EX +
  LOCK_NB)`. On EWOULDBLOCK: `--wait` re-takes it blocking; otherwise exit 3
  ("another run holds the lock") — scheduler-friendly: skip this tick, nothing
  is corrupted, no stale work queues up. Write holder PID into the lock file
  (informational; the flock itself is the lock).
- **P2 — Sweep, validate, re-derive (§8).**
  (a) `rmtree` every `.tmp-snap-*` — discarded unconditionally: never
  reader-visible, content reproducible by re-running.
  (b) Retry deletion of every `.doomed-*` (their doom was already decided and
  lock-gated when they were renamed): `rmtree` to completion. A lock gate is
  not re-taken here — `.doomed-*` is outside the reader namespace
  **[verified]**, so no new reader can have attached since the original EX
  gate; any reader that held SH at doom time was already excluded by it.
  (c) Validate each name from `snaputil.list_snapshots(root)`: read the `.gen`
  sidecar; check `manifest.json` exists, byte size matches, sha256 matches
  (sha256 at ~2.7 GB/s **[measured]**: ~1 ms per 2.7 MB manifest, ≤ 13 ms per
  36 MB); sidecar missing/corrupt → fall back to a full `json.load` + schema
  check (parse at ~260 MB/s **[measured: 0.78 MB in 3 ms]**: ~10 ms per 2.7 MB,
  ≤ 0.14 s per 36 MB). Any snapshot failing both → rename to
  `.corrupt-<name>-<epoch>` (quarantine) + recovery event in the report.
  (d) Committed set = remaining valid snapshots; `gen_max` = max gen.
  Full manifest *parsing* happens only for the prev snapshot (P3) and for
  cheap-check failures; relpath validation (O7) runs on every entry of any
  manifest actually consumed (prev-diff here; readers validate at read time,
  §14). Sweeping crash debris does not affect the exit code; quarantining a
  previously committed snapshot forces exit 2 (a data-loss event worth paging
  on). [P2 total at brief scale: < 0.1 s, S ≤ 7]
- **P3 — Previous snapshot.** `prev` = committed snapshot with max gen (none →
  first run, full-copy mode). Load prev's manifest; project each source's
  `files` map to `{size, mtime}` (§10.2 — the projection rule).
- **P4 — Identity.** Commit timestamp → name (§4.2); `gen_new = gen_max + 1`;
  create staging `.tmp-snap-<name>` *inside the backup root* (same filesystem →
  the P7 rename cannot EXDEV).
- **P5 — Per source, sequentially** (bounds memory by the largest single
  source, §13):
  1. **Scan**: `rels = synccli.scan_files(src.path)` (`synccli.py:10-19`); per
     rel, `synccli.file_state` (`synccli.py:22-25`) inside a per-file OSError
     guard (O3) → `new_files` map + stage `scan` errors. Source path missing /
     unwalkable → one source-level error entry (§9.5); continue with the other
     sources. [0.9 s per 30k files]
  2. **Diff**: `to_copy = synccli.changed_files(prev_projected, new_files)`
     (`synccli.py:36-42`); `deleted = synccli.collect_stale([(rel, rel in
     new_files) for rel in sorted(prev_files)])` (`synccli.py:45-59`) —
     report-only (§10.4). First run: `prev_projected` empty → `to_copy` =
     everything.
  3. **Materialize** into `staging/<source-id>/` in `scan_files`' sorted order
     with a memoized dirname — `os.makedirs` only when the parent changes (the
     sorted list groups siblings: ~300 makedirs instead of 30k per-file calls;
     measured makedirs tax 257 vs 200 µs/file, +28 % **[measured]**; projection
     in §12.5):
     - unchanged (`rel ∉ to_copy`): `os.link(prev/<id>/<rel>,
       staging/<id>/<rel>)`. Hardlink creation does not modify prev — safe
       while a restore reads it (§7.4). Link failure (prev's copy gone, e.g.
       manual deletion): fall back to copying from source; source also gone →
       stage `link` error.
     - changed/new: chunked copy (O2) counting bytes written; then
       **staged-size validation**: `bytes_written != new_files[rel]["size"]` →
       the source changed size mid-copy → remove the staged file, stage
       `copy-race` error, exclude (§9.3). Copy OSError (vanished, EACCES, I/O)
       → stage `copy` error, exclude (O1).
     - Destination-side systemic errors (ENOSPC, EDQUOT, EIO on *staging*
       writes) → abort: exit 1, no commit, staging left for the next sweep.
       Rule: **source-side problems degrade the snapshot honestly;
       destination-side problems abort without publishing** (§9.4).
  4. **Section finalize**: append this source's manifest section (`files` =
     landed entries only, annotated `staged_size`/`via`; `errors`; `deleted`)
     to `manifest.json.partial` inside staging (streamed — the in-RAM maps are
     released before the next source, so peak memory tracks `F_max`, not `F`,
     §13.2). [copy phase 9.6 s full / link+copy 14.4 s incremental at 30k]
- **P6 — Index + report.** `manifest.json.partial` → flush → fsync →
  `os.replace` onto `manifest.json` (atomic within staging, O4); write
  `report.json` the same way; write `.gen` (`"<gen_new> <size> <sha256>"` of
  the final manifest) the same way; fsync the staging directory fd. [dump +
  write + fsync + replace: 0.084–0.098 s for 30k entries / 2.7 MB
  **[measured]**]
- **P7 — Commit.** `os.rename(staging, <root>/snap-<name>)` — the single atomic
  publication instant (I2) [0.23 ms for a 10k-file directory **[measured]**;
  a directory rename is one metadata operation, independent of F **[POSIX]**] —
  then fsync the backup-root directory fd so the rename itself is durable
  [2.7 µs **[measured]**]. Before the rename the run is invisible; after it,
  complete. There is no third state.
- **P8 — Prune (§11).** Under the same run lock: doomed = committed snapshots
  beyond the newest `keep` by gen, minus min-age-protected (`is_stale`);
  per doomed: EX+NB gate → rename `.doomed-*` → rmtree, or defer + report.
  Skipped if zero sources scanned successfully (§9.5), if nothing was
  committed this run, or under `--no-prune` / `--dry-run`.
- **P9 — Release + report.** Close the lock fd (releases the flock
  **[POSIX]**); print the human summary (snapshot name, gen, per-source
  copied/linked/deleted/error counts, bytes, elapsed, recovery events, prune
  outcome); exit 0, or 2 if the error ledger is non-empty.

`--dry-run`: P0–P5.2 only — no staging, no commit, no prune; reports the
would-copy / would-link / would-delete lists per source (via `changed_files` +
`collect_stale`) and the would-prune list (gen order). Mirrors `synccli.sync`'s
dry-run semantics of returning `to_copy` without writing (`synccli.py:81-82`).

## 7. Concurrency model

Three mechanisms, all `fcntl.flock` (BSD flock — macOS and Linux; not Windows,
§1). All three pillars were proven live on this machine **[verified]**:
LOCK_SH blocks LOCK_EX+LOCK_NB with errno 35; SH and SH are compatible; a
SIGKILLed holder's lock is immediately acquirable (no stale-lock state exists).

### 7.1 Run lock — writer × writer

`flock(LOCK_EX)` on `<root>/.lock`. Run×run collisions (the brief's
scheduler-plus-human case) are serialized by mutual exclusion: the second run
exits 3 immediately (default) or blocks until the first finishes (`--wait`).
Prune runs *inside* a run (P8) or as standalone `backupctl prune` under the
same run lock, so run×prune and prune×prune are serialized too. Death releases
the lock automatically **[verified]** — the reason for flock over lock-file
existence (§17.4).

### 7.2 Snapshot locks — reader × writer

Per-snapshot coordination lives on the **snapshot directory fd itself**
(`os.open(dir, O_RDONLY)` + flock — no lock files inside snapshots, so
`snapshot_disk_usage` sees nothing extra beyond `.gen`/manifest/report).
Readers (restore) hold **LOCK_SH** for the whole read; the pruner needs
**LOCK_EX + LOCK_NB** before dooming a snapshot. Consequences: restore ×
restore — SH/SH compatible, unlimited concurrency **[verified]**; restore ×
run — no interaction needed: the run writes only invisible staging and only
*reads* prev (hardlink creation does not touch prev's directory or files);
restore × prune — the gate below.

### 7.3 Prune gate and the reader verify loop

Pruner (holding the run lock), per doomed snapshot: open dir fd →
`flock(EX + NB)`:

- **EWOULDBLOCK** ⇒ an active reader holds SH ⇒ **defer**: the snapshot stays
  committed and visible; report `prune deferred: <name> (reader active)`;
  retry next run. **[verified: EX+NB fails with errno 35 against a live SH
  holder in another process]**
- **Acquired** ⇒ no reader holds it ⇒ `os.rename(<name> → .doomed-<name>)`
  (atomic exit from the reader-visible namespace) ⇒ `shutil.rmtree` ⇒ close fd.

The reader closes the remaining race (it opened the fd *before* the pruner's
EX but locks *after* the rename): after acquiring SH it re-checks
`os.fstat(fd)` vs `os.stat(path)` — `(st_dev, st_ino)` mismatch or ENOENT ⇒
the snapshot was doomed mid-open ⇒ release, re-run `list_snapshots`, retry.
A reader blocked on SH while the pruner holds EX wakes only after the rmtree
completes, holds SH on a deleted inode, fails the verify check, and retries.
In every interleaving the reader either reads a complete committed snapshot or
converges on another one; it never reads a half-deleted tree. Newest-by-gen is
never doomed (I5), so selecting newest always terminates.

### 7.4 Pairwise matrix (all six combinations the brief enumerates)

| Pair | Mechanism | Outcome |
|---|---|---|
| run × run | run lock EX (§7.1) | serialized; second exits 3 or waits — no interleaved writes exist |
| run × restore | staging invisible (I2); hardlinking reads prev only | fully concurrent; neither perturbs the other |
| run × prune | same process / same run lock (I6) | serialized by construction |
| restore × prune | SH vs EX+NB gate, rename-to-doomed, reader verify loop (§7.3) | prune defers, or the reader retries onto a live snapshot; no torn reads |
| restore × restore | SH/SH compatible **[verified]** | fully concurrent |
| anything × a crashed writer | flock auto-release **[verified]**; debris dot-prefixed (I4) | nobody blocks on the dead, nobody sees its debris |

## 8. Crash and corruption recovery

### 8.1 Death-point matrix (the process dies at *any* instruction)

| Death during | Disk state left | Reader-visible? | Recovery (next run) |
|---|---|---|---|
| P0–P4 (before staging writes) | nothing, or an empty `.tmp-snap-*` | no **[verified]** | P2a sweeps; one report line |
| P5 (copies/links streaming in) | partial `.tmp-snap-*` | no | P2a sweeps (discarded); work redone — deterministic, idempotent |
| P6 (`*.partial` written, before `os.replace`) | staging with a partial index | no | swept with staging; a `*.partial` cannot exist outside staging |
| P6 after replace, before P7 rename | complete snapshot content, unpublished | no | P2a sweeps: publication *is* the rename — unpublished = never happened |
| P7 (the rename itself) | atomic **[POSIX]**: old state or new state, never between | — | both outcomes valid: absent → swept; present → committed and complete (P6 finished before the rename, so I2/I3 hold) |
| after P7, before P8 prune | committed snapshot; old ones over retention | yes (valid) | harmless: next run prunes; disk transiently above policy by ≤ one doomed set (§13.4 bound) |
| P8 (EX held; rename-to-doomed done, rmtree partial) | `.doomed-*`, whole or partial | no | P2b completes the rmtree |
| P2c quarantine rename | `.corrupt-*` | no | kept for forensics; re-reported every run until `backupctl repair --purge-quarantine` |
| any point, run lock held | `.lock` with a dead holder's flock | n/a | kernel released it at death **[verified: SIGKILL test]** — no stale lock, no manual cleanup, ever |

### 8.2 Discarded / re-derived / reported (the brief's exact questions)

- **Discarded**: all `.tmp-snap-*` staging debris, unconditionally — it was
  never reader-visible (naming invariant, §2) and is reproducible from the
  sources. `.doomed-*` remnants are not discarded but *completed*: their
  deletion was already decided under the EX gate.
- **Re-derived from the tree**: the snapshot set itself. Every run rebuilds it
  from `snaputil.list_snapshots` + per-snapshot validation (P2c–P2d). There is
  no persistent index to trust or repair — the tree is the only source of truth
  (§4.1) — so "index recovery" reduces to "validate each snapshot's own
  sidecar/manifest; quarantine the ones that fail".
- **Reported**: every sweep, completion, and quarantine event lands in the
  run's stdout summary and `report.json` under `recovery: {swept: […],
  completed_doomed: […], quarantined: [{name, reason}]}`; quarantine forces
  exit 2 (§6 P2).

### 8.3 Corrupt / half-written index — the two artifacts, both covered

1. **A half-written `manifest.json` cannot be observed as a result of process
   death**: it is written `*.partial` + fsync + `os.replace` inside staging
   (atomic — O4) *before* staging itself is atomically published (I2). If a
   visible snapshot nonetheless fails validation (disk rot, manual edit,
   external tooling), P2c quarantines the whole snapshot to
   `.corrupt-<name>-<epoch>` and reports it. Quarantine, not delete: a
   committed snapshot failing index validation may still hold recoverable
   bytes (the tree can be intact even when the index is not), and the design
   never destroys data automatically when the failure is not understood.
   `backupctl repair --dry-run` shows the same analysis without mutating;
   `--apply` performs sweep+quarantine outside a full run; `--purge-quarantine`
   deletes quarantined material after a human has looked.
2. **No central/root index exists** (§4.1), so the "corrupt central index"
   class is empty by construction. The state that survives crashes is exactly:
   committed snapshots (revalidated each run), gen (sidecar + manifest,
   re-read each run), and the lock (kernel-managed).

## 9. Vanishing, unreadable, and racing source files

### 9.1 Where a file can fail

| Stage | Failure | Detection |
|---|---|---|
| `scan` | vanished/unreadable between `scan_files` listing and the `file_state` stat | per-file OSError guard around `file_state` (O3; fail-fast **[verified]**) |
| `copy` | vanished (ENOENT), unreadable (EACCES), I/O error mid-read | OSError from the chunked copier (O1; the silent-skip lie **[verified]**) |
| `copy-race` | file rewritten to a *different size* while being copied | bytes-written ≠ scan-time size (§9.3) |
| `link` | unchanged file's copy missing in prev *and* source gone | `os.link` ENOENT → copy fallback → copy ENOENT |

### 9.2 What the snapshot then contains, and what the run reports

Uniform rule — **identical for scheduler and human runs** (no `isatty()` branch
exists anywhere; the contract is exit codes + a machine-readable report):

- The snapshot contains **every file that landed**: successfully copied (with
  bytes-written == scan-time size) or successfully linked. A failed file is
  absent from `manifest.files` — I3 holds by construction because the manifest
  is built from landing outcomes, never from intent (the exact inversion of
  `synccli.py:85-86`).
- Every failure is recorded in `manifest.sources.<id>.errors` with `rel`,
  `stage`, `errno`, message — *inside* the snapshot, so the record is as
  durable and atomically published as the data itself.
- The run prints a per-source error summary and exits **2** (committed, with
  file-level errors); exit **0** means every scanned file landed. Consumers can
  reconcile `stats.scanned` vs `stats.copied + stats.linked` and read `errors`
  for detail.
- Rationale for continuing rather than aborting: one vanished temp file must
  not waste the whole backup; nothing is silently lost because the errors are
  committed alongside the data. Aborting is reserved for destination-side
  failures (§9.4) and total-source failure (§9.5).

### 9.3 The mid-copy race, precisely

Copies are chunked (O2) and count bytes. Source **grows or shrinks** during the
copy ⇒ bytes-written ≠ scan-time size ⇒ the staged file is removed, a
`copy-race` error is recorded, and the file is excluded — the snapshot stays
I3-consistent, and the next run sees the file as new (absent from this
manifest) and re-copies it: convergence in one retry, no manual step. Source
**rewritten at identical size** between scan-stat and copy-open is undetectable
at (size, mtime) granularity: the snapshot then contains the *newer* bytes
under the *older* recorded mtime — content strictly fresher than the index
claims, the benign direction; the next run detects it (source mtime now differs
from the recorded one) and re-copies. This is the design's single consistency
slack and it is bounded: bytes may be newer than `mtime` claims — never older,
never missing-while-listed (§10.3 for the full miss list).

### 9.4 Destination-side failures abort

ENOSPC / EDQUOT / EIO while writing *staging* are systemic, not per-file: the
run aborts immediately (exit 1), does **not** commit, leaves `.tmp-snap-*` for
the next sweep (I4), and reports the errno. P8 prune never runs after a failed
commit, so a failed run can never shrink the backup set (I5, reinforced).

### 9.5 Whole-source failures

A configured source directory missing or unwalkable at scan time ⇒ one
source-level `errors` entry (stage `scan`, `rel: ""`); the remaining sources
still back up; exit 2. If **zero** sources scanned successfully, the run aborts
without committing (exit 1): an all-empty snapshot would look restorable while
representing nothing. "Source failed" is thus distinguished from "source
legitimately empty" — an empty directory scans cleanly to 0 files / 0 errors
and commits normally.

## 10. Change detection: granularity and its misses

### 10.1 Granularity

Per file, the pair `(size, mtime)` produced by `synccli.file_state`
(`synccli.py:22-25`), compared by `synccli.changed_files` (`synccli.py:36-42`)
against the pair recorded in the previous snapshot's manifest. Equal ⇒
unchanged ⇒ hardlinked from prev: **zero data bytes read or written** for that
file — the brief's "recognize the files that have not changed … instead of
copying them again", satisfied at per-file granularity. Different, or absent
from prev ⇒ copied. `mtime` is a float64 of seconds: on APFS (ns timestamps)
the float retains ~µs precision, and JSON round-trips it exactly **[verified:
0 mismatches in 1000 round trips of now-sampled timestamps]**, so cross-run
comparisons are exact, not approximate.

### 10.2 The projection rule (a real trap in reusing `changed_files`)

`changed_files` compares whole state dicts (`old_manifest[rel] != state`,
`synccli.py:40`). `backupctl` manifests annotate entries with `staged_size`
and `via` (§4.4); diffing an annotated prev entry against an unannotated fresh
`file_state` result would mark **every unchanged file as changed** —
**[verified: `changed_files({"a": {size, mtime}}, {"a": {size, mtime, via,
staged_size}})` returns `["a"]`; on identical `{size, mtime}` pairs it returns
`[]`]**. Therefore P3 projects prev entries to `{size, mtime}` before diffing.
Rule: **annotation keys never enter the diff.** (Regression test §16.12.)

### 10.3 What this granularity can miss (explicit, per the brief)

An edit is missed iff it changes bytes while leaving *both* size and stored
mtime equal:

1. **mtime-restoring writes** — in-place overwrite followed by `utimes` /
   `touch -r` rollback; tools that deliberately preserve mtime; editors that
   write in place and restore timestamps.
2. **Same-tick edits on coarse-timestamp filesystems** — if a source lives on a
   filesystem with 1 s (or coarser) mtime granularity (HFS+, some SMB/FAT
   mounts), an edit within the same timestamp tick as the last scan *and* with
   unchanged size is missed. On APFS/ext4 (ns timestamps) the window shrinks to
   the float64's ~µs precision (§10.1).
3. **Same-size in-place overwrite combined with (1)** — e.g. `dd
   conv=notrunc` changes mtime (caught), but `dd conv=notrunc` + timestamp
   restore falls under (1).

Also not captured at all (scope statement, §1): permissions, ownership,
xattrs, ACLs — `file_state` records only size/mtime and the copier moves bytes;
restore recreates files with default modes.

Opt-in `--checksum` closes misses (1)–(3): hash each source file (sha256) and
compare against a `sha256` field carried in prev-manifest entries (recorded for
files copied while `--checksum` was on; entries lacking it fall back to
(size, mtime) and are re-hashed into the new manifest). Cost: reads all `B`
bytes every run — `B / 500 MB/s + F × 200 µs` ≈ 2.1 s + 6.0 s ≈ **8.1 s per
1 GB / 30k files** on this machine **[derived from measured constants: 200 µs
per small-file open+read, §12.1; sha256 itself at 2.7 GB/s is negligible]** —
about +50 % on a steady-state run at brief scale. Default off; with the default
on, the misses are exactly the three listed.

### 10.4 Deletions

`changed_files` reports only new/changed files (it iterates the *new* manifest,
`synccli.py:39`) — deletions are invisible to it. `backupctl` computes them
with `collect_stale` (`synccli.py:45-59`): items = prev relpaths, each marked
fresh iff still present in the new scan; the stale result is exactly prev−new
**[verified: → `["b.txt"]`]**, recorded in `manifest.sources.<id>.deleted` and
in the report. No staging action is needed — the new snapshot is built from the
fresh scan, so deleted files are absent structurally (§1) — unlike
`synccli.sync`'s destination, which keeps them forever (O5).

## 11. Retention

### 11.1 Policy

**Count-based with an optional age floor.** After each committed run (P8):

```
doomed = { s ∈ committed : gen_rank_from_newest(s) > keep }
         − { s : not is_stale(s_dir, now − min_age_seconds) }     # younger than min_age ⇒ protected
```

`keep` default 7, validated `keep ≥ 1` (I5 — the `prune_snapshots(root, 0)`
finding, O6). The min-age guard reuses `snaputil.is_stale` (`snaputil.py:66-73`)
with `ref_epoch = now − min_age` captured once per run; default `min_age = 0`
disables it. Newest-by-gen is never doomed by construction, plus a
pre-deletion assertion (I5). Standalone `backupctl prune [--keep K]
[--min-age-hours H] [--dry-run] [--report-freed]` applies the same policy under
the same run lock; `--dry-run` prints the doomed list using the same selection
arithmetic as `snaputil.py:30-33`, on gen order.

### 11.2 Why this policy

Evals runs are frequent and mostly redundant; count-based retention bounds disk
deterministically (§11.4/§13.4) while keeping the newest `keep` restore points
— "deletion must never leave the user without a usable snapshot" is I5,
guaranteed by three independent mechanisms: `keep ≥ 1` validation,
newest-never-doomed construction + assertion, and prune-only-after-successful-
commit. The min-age guard covers the burst case (dozens of same-day runs push
yesterday's only-good snapshot past the count) at the cost of one stat per
snapshot.

### 11.3 Deletion mechanics (override O6, in full)

Per doomed snapshot, under the run lock: `fd = os.open(dir, O_RDONLY)` →
`flock(fd, LOCK_EX + LOCK_NB)`:

- **EWOULDBLOCK (errno 35)** ⇒ a reader holds SH ⇒ **defer**: the snapshot
  stays committed and visible; report `prune deferred: <name> (reader
  active)`; retried automatically next run. **[verified against a live SH
  holder in another process]**
- **Acquired** ⇒ no reader ⇒ `os.rename(<name> → .doomed-<name>)` (atomic exit
  from the reader-visible namespace; any reader that raced in behind us is
  caught by its verify loop, §7.3) ⇒ `shutil.rmtree(.doomed-<name>)` ⇒ close
  fd. A crash anywhere in this sequence leaves `.doomed-*`, completed by the
  next run's P2b (§8.1).

This replaces the bare `shutil.rmtree(os.path.join(backup_root, name))` of
`snaputil.py:35`. Physical bytes freed = blocks of files with `st_nlink == 1`
at deletion time (unique to this snapshot); shared inodes survive in newer
snapshots **[POSIX]**. `--report-freed` computes that exactly via an O(F) stat
walk of the doomed tree (30k files ≈ 0.9 s **[derived: 16.8 µs per isolated
stat, measured; 29 µs per stat-in-walk, measured]**); the default report uses
the §13.4 estimate. rmtree itself: 0.81 s per 10k-file nested tree
**[measured]** ⇒ ≤ ~2.4 s per doomed 30k-file snapshot.

### 11.4 Growth bound (the brief's "the backup root only ever grows")

Steady-state physical disk is bounded by §13.4's formula
`B + (S−1)·B̄_c + S·F·~590 B`: at brief scale (B = 1.03 GB, S = 7, F = 30k,
B̄_c = 25 MB) ≈ 1.03 GB + 150 MB + 124 MB ≈ **1.3 GB, flat thereafter**
**[derived from measured constants: 505 B APFS metadata per hardlink; 77–91 B
per manifest entry]**. Transients above the bound: one doomed-but-deferred
snapshot's unique bytes (§11.3), one in-flight staging tree (≤ B + F·590 B,
swept on death), and quarantined material — the only namespace not bounded by
policy, human-purged by design (§8.3).

## 12. Performance budget — initial full backup and steady state

### 12.1 Where the numbers come from

All constants were measured on this machine (Mac15,11 / Apple M3 Max / 36 GB /
internal APFS / Python 3.10.11) against a generated tree of **30,000 files /
1,034,649,600 B (~1.03 GB)** across 3 directories (27k × 4 KiB + 2.9k × 64 KiB
+ 100 × 7 MiB — the brief's exact scale: "~1 GB, tens of thousands of files"),
with `/bin/sync` barriers between phases so dirty-page writeback from one phase
does not contaminate the next. Full tables: Appendix A; reproduction:
Appendix B.

| Operation | Measured | Per-unit |
|---|---|---|
| `scan_files` + `file_state` manifest build, 30k files (`synccli.py:10-33`) | 0.87–0.93 s | 29 µs/file (34.5k files/s); isolated stat 16.8 µs |
| **Full backup pass end-to-end** (scan + staged chunked copy of all 30k / 1.03 GB + manifest fsync/replace + rename) | **10.6 s** (0.93 + 9.60 + 0.10 + 0.0002) | 320 µs/file copy incl. makedirs; 108 MB/s effective |
| Incremental pass end-to-end (333 changed files / 25.2 MB; 29,667 hardlinks) | 15.4 s (0.88 + 14.39 + 0.08) | 480 µs per materialized file |
| `os.link`, isolated, 10k links | 3.45 s | 345 µs/link |
| 4 KiB chunked copy, isolated (without / with per-file makedirs) | 200 / 257 µs per file | makedirs tax +28 % |
| `json.dump` 30k-entry manifest + write + fsync + `os.replace` | 0.054 s dump; 0.084–0.098 s total | 77–91 B/entry on disk; `json.load` ~260 MB/s |
| `os.rename` 10k-file directory (same fs) + parent-dir fsync | 0.23 ms + 2.7 µs | O(1) in F |
| `synccli.copy_file` whole-read, 512 MB file | 0.13 s, **peak RSS 550.6 MB** (baseline 13.5 MB) | O(file size) RAM — O2 |
| Sequential 1 GiB copy, chunked / `shutil.copyfile` | 0.16 s / 0.17 s (6.3–6.6 GB/s) | page-cache speed — see honesty note (a) |
| `os.fsync` per small file / macOS `F_FULLFSYNC` | 151 µs / 9.64 ms | §12.4 |
| sha256 throughput | 2.8 MB in 0.98 ms; 10 MB in 3.7 ms | ~2.7 GB/s |
| `shutil.rmtree` 10k-file nested tree / isolated `os.unlink` | 0.81 s / 89 µs each | prune cost, §11.3 |
| APFS physical metadata per hardlink (df delta, fresh 400 MB APFS image, 2k links) | 988 KB | 505 B/link |
| Manifest RAM: peak-RSS delta building 30k-entry maps | +13.1 MB | 436 B/entry |

Two honesty notes. **(a)** A standalone sequential 1 GiB copy measures
6.3–6.6 GB/s — that is page-cache speed, not disk; the trustworthy number is
the end-to-end pass, which is **metadata-bound, not bandwidth-bound**: 30k ×
320 µs ≈ 9.6 s accounts for the entire copy phase. **(b)** Per-file metadata
latencies on this machine (300–500 µs for copy/link, where a clean Linux box
typically shows 10–50 µs) carry what appears to be an endpoint-security
syscall tax; the budget below is therefore an upper bound *for this machine
class*, and it is the model — not the constants — that ports. Re-measure
constants elsewhere with the Appendix B procedure.

### 12.2 The budget (initial full backup has a clock on it)

**Initial full backup of a ~1 GB / ≤ 50k-file tree: ≤ 60 s wall-clock on the
reference machine.** Derivation:

- Extrapolation model: `T_full(F, B) ≈ F × 350 µs + B / 500 MB/s`, where
  350 µs/file is the measured full-pass per-file cost (320 µs, rounded up) and
  500 MB/s is a conservative bandwidth floor — 8× below the lowest sequential
  rate measured on this machine (4.1 GB/s, `synccli.copy_file` on 512 MB) and
  below any plausible cold-read internal-NVMe rate; at brief scale the byte
  term hides inside the per-file term anyway (note (a)).
- At the brief's scale (30k files, 1.03 GB): model gives 10.5 s + 2.1 s ≈
  12.6 s vs **10.6 s measured end-to-end** — the model is validated against
  the measurement it extrapolates from.
- At the model's envelope (50k files, 2 GB): 17.5 s + 4.0 s = 21.5 s.
- Budget = 21.5 s × ~2.8 headroom ≈ **60 s**. Headroom covers: cold-cache
  reads (+≤ B / 1.5 GB/s ≈ 0.7 s per GB **[derived]** — conservative NVMe
  sequential-read floor; *not* measured under cache purge, and labeled as
  such), first-run variance, and P2 validation of S existing manifests
  (≤ 7 × 13 ms by the measured sha256/load rates — negligible).

Phase-level caps at brief scale: scan ≤ 2 s; copy ≤ 45 s; index + commit ≤ 2 s;
prune ≤ 3 s (steady-state doomed snapshots rmtree at the measured 0.81 s/10k
files; the *first* run prunes nothing).

**Steady-state incremental run: ≤ 45 s for F ≤ 50k on the reference machine.**
Model `T_inc(F, f_c, B_c) ≈ F × 510 µs + f_c × 320 µs + B_c / 500 MB/s`
(510 µs = measured incremental materialization per file, 480 µs, rounded up);
measured 15.4 s at 30k files / 333 changed; at 50k: 25.5 s + small terms;
× ~1.75 headroom ⇒ 45 s.

**Where incremental actually pays (honest statement).** At B ≈ 1 GB on this
machine the incremental pass (15.4 s) is *slower in wall-clock* than the full
pass (10.6 s), because per-file hardlink creation (345–480 µs) costs about what
a per-file small copy costs (320 µs) — both metadata-tax-dominated (note (b)).
The measured wins are exactly what the brief demands — "recognize the files
that have not changed … instead of copying them again": **source bytes read
25.2 MB vs 1.03 GB (41×)** **[measured]** and **physical disk per snapshot
~16 MB + changed bytes vs ~1.03 GB (64×)** (§13.4) **[derived from measured
505 B/link]**. The wall-clock win grows with B and with average file size: at
B = 100 GB the full pass is bandwidth-bound (≥ 100 GB / 500 MB/s = 200 s
minimum) while the incremental pass stays at F × 510 µs + changed-bytes term.
On a machine without the metadata tax (10–50 µs link cost), the incremental
pass at brief scale would be ~1–2 s **[derived]**.

### 12.3 Validation loop

The budget is guarded by a test (§16.20, `test_budget_smoke`): a 1k-file /
32 MB run must finish within 5× the model's prediction for that scale — a
machine-relative tripwire that fails when constants drift (new EDR, network
volume, Python regression), forcing re-derivation instead of silent rot.

### 12.4 fsync policy (durability vs the clock)

Process death — the brief's threat — needs no fsync at all: rename atomicity
and flock release are kernel guarantees, valid for every surviving process
regardless of page-cache state **[POSIX]**. For power-loss hardening:
`manifest.json`, `report.json`, `.gen` are fsynced inside staging, the staging
directory fd is fsynced before the rename, and the backup-root directory fd is
fsynced after it (dir fsync: 2.7 µs — free). Data files are **not** fsynced
per-file by default: measured 151 µs/file for `os.fsync` (30k files ⇒ +4.5 s,
+42 % on the full pass) and 9.64 ms/file for macOS `F_FULLFSYNC` (⇒ +290 s — that addition alone is ~5× the entire 60 s budget; rejected as a
default) **[measured]**. Opt-in `--fullfsync`
exists for power-loss-paranoid deployments, cost stated in the flag's help.
Consequence, stated plainly: after a *power loss* (not process death), a
committed snapshot's data files may be stale or zero-filled while its manifest
is intact; P2c validation catches structurally broken manifests, and
`--fullfsync` is the knob for those who need byte-level durability.

### 12.5 One designed-in optimization (projection — labeled as such)

P5.3 materializes in `scan_files`' sorted order (`synccli.py:19`) with a
memoized dirname: `os.makedirs` runs only when the parent directory changes —
~300 calls instead of 30k at brief scale. From the measured constants
(345 µs/link isolated vs 480 µs/link in-pass with per-file makedirs; makedirs
tax +28 % on copies), this projects the steady-state incremental pass to
30k × 345 µs + 300 × makedirs ≈ **10.4–11.5 s** (−25 %) and the full pass's
copy phase to ~6–7 s for small-file-dominated trees. These two numbers are
**[derived]** projections from measured components, not end-to-end
measurements; the budgets in §12.2 deliberately do *not* bank them.

## 13. Scaling: three directories today, a few dozen over time

Symbols: §2. Constants: §12.1 (all measured on the reference machine).
Every row is an explicit bound — a number, a formula over N/F/B/S, or a
measured constant — per the brief's requirement.

### 13.1 What grows with what

| Quantity | Bound | Basis |
|---|---|---|
| Per-run wall, first full | `F × 350 µs + B / 500 MB/s` (≤ 60 s envelope at 50k/2 GB) | §12.2; measured 10.6 s @ 30k/1.03 GB |
| Per-run wall, steady incremental | `F × 510 µs + f_c × 320 µs + B_c / 500 MB/s` (≤ 45 s envelope at F = 50k) | §12.2; measured 15.4 s @ 30k/333 changed |
| Per-run wall, P2 validation overhead | `S × (sidecar read + sha256 ≈ manifest_bytes / 2.7 GB/s)` + one full parse of prev (`manifest_bytes / 260 MB/s`) ⇒ ≤ 7 × 13 ms + 0.14 s even at 40-dir manifests (36 MB) | measured sha256 / json.load rates |
| Per-run wall, prune | ≤ one rmtree per newly-doomed snapshot: `F_doomed × ~81 µs` (0.81 s / 10k files) + O(S) gate attempts | measured rmtree/unlink |
| Per-run peak RSS | `~17 MB base + 2 × F_max × 436 B` (prev projection + fresh map for ONE source at a time — P5 is sequential and sections stream to `manifest.json.partial`) ⇒ ≈ 26 MB for any N of 10k-file sources; naive hold-everything alternative would be `F × 436 B` (174 MB at F = 400k) — rejected design, bound stated for contrast | measured 436 B/entry (peak-RSS delta), 17.2 MB baseline |
| Per-run source reads (I/O) | first: `B`; steady: `B_c` only — unchanged files cost zero data reads (stat only); `--checksum`: `+B` | design; measured `changed_bytes` 25.2 MB vs 1.03 GB |
| Per-run writes (I/O) | `B_c + F × ~85 B` (manifest) + O(1) sidecar/report | measured 77–91 B/entry |
| Per-snapshot physical disk | first: `B + F × 590 B` (505 B hardlink/dir metadata + 85 B manifest); subsequent: `B_c + F × 590 B` | measured 505 B/link (APFS df delta), 77–91 B/entry |
| Backup-root total physical disk (S retained) | `B + (S−1) × B̄_c + S × F × 590 B` + transients (≤ 1 deferred doomed snapshot's unique bytes; ≤ 1 staging tree `B + F × 590 B`; quarantine = human-purged). Brief scale, S = 7: ≈ 1.03 GB + 6 × 25 MB + 7 × 17.7 MB ≈ **1.3 GB, flat** | derived from measured constants |
| Logical size reported per snapshot | ≈ `B` for *every* snapshot — `snapshot_disk_usage` sums `st_size` per path (`snaputil.py:50`) and cannot see hardlink sharing (du-style). `backupctl list` prints it labeled *logical*, with the physical bound above printed alongside, so the over-report is never misread as disk growth | code read + measured sharing |
| Index (manifest) size per snapshot | `F × 77–91 B` ⇒ 2.7 MB @ 30k; 31–36 MB @ 400k | measured |
| Grows with **N alone** | config parse O(N); per-source fixed work (root scandir, staging subtree creation, section framing) ~O(1) each; NN/gen assignment O(S). A 40th *empty* source adds ~ms | design; constants above |
| Stays flat / O(1) per run | locks (2 fds); publish rename (0.23 ms at 10k files — one metadata op, independent of F); root-dir fsync (2.7 µs); sweep (O(leftovers), normally 0); staging directories alive at any instant ≤ 1; quarantine operations O(1) per event; run-lock contention check O(1) | measured |

### 13.2 Why memory tracks `F_max`, not `F`

P5 processes sources **sequentially** and streams each source's manifest
section to `manifest.json.partial` as it finishes, releasing that source's maps
before the next. Co-resident at any instant: prev's projected map + the fresh
map **for one source** ⇒ `2 × F_max × 436 B`. At 40 sources × 10k files:
2 × 10k × 436 B ≈ 8.7 MB over the ~17 MB interpreter base — the same as today.
Crash-safety is unaffected: a `*.partial` manifest only ever exists inside
invisible staging (§8.1); atomicity comes from the P6 replace + P7 rename, not
from when bytes were written.

### 13.3 Worked extrapolation: 40 directories of today's shape

40 × (10k files, 345 MB) ⇒ F = 400k, B = 13.8 GB, S = 7:

- steady incremental run ≈ 400k × 510 µs ≈ **204 s ≈ 3.4 min** (+ changed
  terms) **[derived]**;
- first full run ≈ 400k × 350 µs + 13.8 GB / 500 MB/s ≈ 140 s + 28 s ≈
  **168 s** — on this machine the full run is *cheaper in wall-clock* than the
  incremental one (the metadata-tax anomaly of §12.2: link 345–480 µs ≥ copy
  320 µs per file); the incremental still wins bytes-read (B_c vs 13.8 GB) and
  disk (§13.1);
- peak RSS ≈ 17 MB + 8.7 MB ≈ **26 MB** (flat in N — §13.2);
- backup-root physical disk ≈ 13.8 GB + 6 × B̄_c + 7 × 400k × 590 B ≈
  **13.8 GB + 1.65 GB + 6 × B̄_c**, flat thereafter;
- manifest per snapshot ≈ 400k × 85 B ≈ **34 MB**; P2 validation ≈ 7 × 13 ms
  + 0.14 s ≈ **0.23 s** per run.

### 13.4 Per-snapshot physical formula, terms named

`physical(snapshot k) = B_changed(k) + F × ε_meta + F × ε_index`, with
`ε_meta = 505 B` (APFS per-hardlink metadata: 988 KB df-delta / 2000 links on
a fresh APFS image **[measured]**; the first snapshot pays inode+data instead:
`B + F × ε_dirent`, same order) and `ε_index = 77–91 B` **[measured]**. The
formula is filesystem-specific in `ε_meta`; the *structure* (changed bytes +
O(F) metadata) holds on any POSIX fs, and `--report-freed` (§11.3) measures the
true constants on the deployed fs.

## 14. Reader (restore) contract

Restore is separate tooling (per the brief); `backupctl` defines the contract
it must follow and ships a reference implementation, `open_snapshot()`, so
readers inherit the protocol instead of re-deriving it.

```python
@contextlib.contextmanager
def open_snapshot(backup_root, name=None):
    """Yield a locked, validated handle on one committed snapshot.

    name=None selects newest by gen (.gen sidecars). Retries when the target
    is pruned mid-open (verify loop, §7.3); newest-by-gen is never doomed
    (I5), so selection always terminates.
    """
    while True:
        if name is None:
            name = newest_by_gen(snaputil.list_snapshots(backup_root))  # snaputil.py:8-20
        try:
            fd = os.open(os.path.join(backup_root, name), os.O_RDONLY)
        except FileNotFoundError:
            if name_pinned: raise SnapshotPruned(name)
            continue                                   # re-select
        try:
            fcntl.flock(fd, fcntl.LOCK_SH)             # blocking; coexists with other readers
            st_fd, st_path = os.fstat(fd), os.stat(os.path.join(backup_root, name))
            if (st_fd.st_dev, st_fd.st_ino) != (st_path.st_dev, st_path.st_ino):
                continue                               # doomed mid-open → release, retry
            break
        finally:
            ...  # close fd on any retry path (releases the flock)
    try:
        yield SnapshotHandle(fd, name)                 # all reads via dir_fd-relative opens
    finally:
        os.close(fd)                                   # releases LOCK_SH
```

`SnapshotHandle` rules (each grounded in a verified failure mode):

1. **Read through the locked fd**: `os.open("manifest.json", os.O_RDONLY,
   dir_fd=fd)` and per-file opens relative to subdir fds — after the SH lock
   and verify pass, path-independent reads cannot be perturbed by any rename
   or prune **[POSIX: dir_fd-relative opens follow the locked inode]**.
2. **Validate before mapping** (O7): reject any manifest `files` key that is
   absolute or whose `os.path.normpath` starts with `..`, *before* passing it
   to `snaputil.safe_snapshot_path` (`snaputil.py:54-63`) — which alone would
   map `"sub/../../../etc/passwd"` to a path resolving to `/etc/passwd` and an
   absolute entry straight out of the snapshot **[verified]**. `backupctl`-
   written manifests cannot contain such entries (`os.path.relpath` of walked
   files, `synccli.py:17`); validation defends against corrupt or hostile
   on-disk manifests. On rejection: abort the read loudly (the snapshot fails
   I3-class trust), report, non-zero exit.
3. **Integrity check per file**: fstat each opened file and compare against
   the manifest's `staged_size`. Mismatch or ENOENT ⇒ abort loudly — impossible
   for a valid committed snapshot under SH (I3 + I1 + the prune gate), so its
   occurrence means corruption, and a partial restore must never masquerade as
   success.
4. **No writer cooperation needed**: readers never take the run lock, never
   mutate the backup root; a run in flight is invisible to them (I2) and
   hardlinking from the snapshot being read does not perturb it (§7.4).
5. **The only manifest consumed is a committed one**: staging is dot-prefixed
   and unlisted **[verified]**, so there is no "read the newest, ask if it's
   done" step anywhere — the brief's second demand, discharged by construction.

## 15. CLI, config, exit codes

### 15.1 Surface (same argparse style as `synccli.py:90-99`, `snaputil.py:76-88`)

```
backupctl run    [--config PATH] [--dry-run] [--wait] [--checksum] [--fullfsync] [--no-prune]
backupctl list   [--config PATH]            # name, gen, logical size (snapshot_disk_usage, labeled),
                                            # physical estimate (§13.4), files, errors, prev
backupctl prune  [--keep K] [--min-age-hours H] [--dry-run] [--report-freed]
backupctl repair [--dry-run | --apply] [--purge-quarantine]   # §8.3 analysis outside a full run
```

`--wait`: block on the run lock instead of exiting 3. `--checksum`,
`--fullfsync`: §10.3, §12.4 (help text states the measured costs). Machine-
readable output: every command can emit `--json` (same documents as
`report.json`).

### 15.2 Config (`backupctl.json`; JSON, matching the repo's stdlib-JSON style — `synccli.py:3,75-86`)

```json
{ "backup_root": "/abs/path/one/filesystem",
  "keep": 7,
  "min_age_hours": 0,
  "sources": [ { "id": "evals-a", "path": "/abs/path/to/evals/a" }, … ] }
```

Validation (P0, failures → exit 1 with the rule named): `backup_root` absolute;
`keep` integer ≥ 1 (I5 / O6 — the verified `prune_snapshots(root, 0)`
deletes-everything finding); `min_age_hours` ≥ 0; `sources` non-empty; each
`id` unique, matching `^[A-Za-z0-9][A-Za-z0-9._-]*$`, not in
`{manifest.json, report.json}`, not dot-prefixed — ids become subdirectory
names inside snapshots, so they must not collide with the snapshot-level index
files, and dot-prefixed subtrees would be invisible to `scan_files`-style
walkers (`synccli.py:14`) used by readers. Source `path` existence is *not* a
config fatal (§9.5).

### 15.3 Exit codes — the scheduler/human contract (identical for both; no TTY-conditional behavior exists)

| Code | Meaning |
|---|---|
| 0 | committed (or dry-run/repair/list/prune completed); every scanned file landed; no quarantine events |
| 1 | fatal, nothing committed: invalid config, backup_root unusable, destination-side I/O failure (§9.4), all sources failed (§9.5), name collision |
| 2 | committed with errors: file-level errors (`scan`/`copy`/`copy-race`/`link`), source-level errors, or a quarantine/recovery event (§6 P2) |
| 3 | run lock busy (fail-fast mode only) |

## 16. Test plan (`test_backupctl.py`, `unittest` style of `test_synccli.py`)

Crash and concurrency tests use real subprocesses (a runner with an injectable
pause/abort point) — in-process mocks cannot prove flock/rename behavior.

1. `test_staging_invisible`: mid-run (paused in P5), `snaputil.list_snapshots`
   shows only the prior set (regression for §2 **[verified]** property).
2. `test_atomic_publish`: after commit, `snap-*` contains tree + manifest +
   report + `.gen` simultaneously; before, nothing exists under any `snap-`
   name.
3. `test_crash_sweep`: SIGKILL the runner mid-P5 → no visible debris, flock
   free (second run starts immediately), next run sweeps `.tmp-snap-*`,
   commits, exit 0, report lists the sweep.
4. `test_lock_busy_and_wait`: two concurrent runs → second exits 3; with
   `--wait` it blocks then succeeds; ordering by gen is correct.
5. `test_corrupt_manifest_quarantine`: truncate a committed `manifest.json` →
   next run quarantines to `.corrupt-*`, reports, exits 2, remaining set
   intact; `repair --dry-run` shows the same without mutating.
6. `test_missing_between_scan_and_copy` (hook deletes a file after P5.1):
   entry absent from `manifest.files`, present in `errors` (stage `copy`),
   absent from the tree, exit 2.
7. `test_unreadable_file`: chmod-0 source → stage `copy` error; assert the
   manifest does **not** list it (the anti-`synccli.sync` regression: the
   demonstrated I3 violation, §3).
8. `test_copy_race_size_change` (hook grows the file during copy): stage
   `copy-race`, staged file removed, excluded; next run re-copies it
   (convergence, §9.3).
9. `test_i3_holds`: for every committed snapshot produced by any test: every
   manifest entry exists in the tree with size == `staged_size`, and every
   tree file under `<source-id>/` is listed (no orphans either direction).
10. `test_incremental_shares_inodes`: unchanged files have equal `st_ino`
    across consecutive snapshots; changed files differ; a run with zero changes
    copies 0 bytes (`stats.copied == 0`) — the analogue of
    `test_second_sync_is_noop` (`test_synccli.py:48-51`).
11. `test_hardlink_prune_safety`: prune snapshot k; files shared with k+1
    still readable and byte-identical; files unique to k are gone.
12. `test_projection_no_false_positives`: prev manifest with `via`/
    `staged_size` annotations → unchanged files are linked, not re-copied
    (§10.2 regression).
13. `test_deletions_reported`: remove a source file → next manifest's
    `deleted` lists it; new snapshot lacks it; old snapshot still has it (I1).
14. `test_prune_defers_under_reader`: reader holds SH via `open_snapshot` →
    prune reports deferral, snapshot still committed and listed; after
    release, next prune deletes it; SIGKILL the pruner mid-rmtree → `.doomed-*`
    left, next run completes it (P2b).
15. `test_prune_never_newest`: keep=1 over many snapshots → newest by gen
    survives; config `keep: 0` rejected exit 1 (I5/O6 regression).
16. `test_reader_verify_loop`: rename the selected snapshot between listing
    and locking (hook) → `open_snapshot` converges on newest-by-gen; never
    yields a half-deleted tree; pinned-name variant raises `SnapshotPruned`.
17. `test_min_age_guard`: with `min_age_hours`, an old-but-protected snapshot
    survives prune while an unprotected newer-ranked one is doomed
    (`is_stale` semantics, `snaputil.py:66-73`).
18. `test_gen_beats_name_order`: fabricate a backward clock jump (names sort
    inverted vs gens) → prev-selection and prune follow gen (O8 regression).
19. `test_dry_run_no_mutation`: dry-run leaves the backup root byte-identical.
20. `test_budget_smoke`: 1k-file / 32 MB run completes within 5× model
    (§12.3 tripwire).
21. `test_path_escape_validation`: crafted manifest with `../x` and absolute
    entries → rejected at P2c (quarantine) and by `open_snapshot` (§14.2, O7
    regression against the **[verified]** escapes).
22. `test_source_missing_vs_all_missing`: one missing source → exit 2, others
    committed; all missing → exit 1, nothing committed (§9.5).

## 17. Alternatives considered and rejected

1. **Central root index (`index.json`)** — one file listing all snapshots.
   Rejected: a second source of truth that can disagree with the tree, needs
   its own atomic-update + crash-recovery protocol, and *creates* the
   half-written-index class the brief asks to recover from. The tree-as-index
   design re-derives the snapshot set every run (`list_snapshots` + sidecar
   validation), so root-level corruption has nothing to corrupt (only `.lock`).
2. **Delta / manifest-only snapshots** (entries point into older snapshots or
   a content-addressed store) — saves the per-run materialization tax
   (`F × 345–480 µs`). Rejected for v1: breaks self-containment — every
   `snaputil` helper assumes real trees (`snapshot_disk_usage` walks files,
   `prune_snapshots` rmtrees freely), pruning becomes refcounted, and I3
   becomes a cross-snapshot global property instead of a per-snapshot local
   one. Documented escape hatch if the metadata tax becomes intolerable at
   scale; the §13 cost model applies unchanged to the decision.
3. **Rsync-into-latest** (mutate the newest snapshot in place each run; zero
   per-run materialization) — rejected: readers observe mid-update trees
   (violates I1/I2 — the brief's first two demands), and a crash leaves a
   mixed-generation tree with no way to tell which files belong to which run
   (violates I3/I4).
4. **Existence-based locks** (lockfile / PID file / `mkdir` locking) —
   rejected: a crashed holder leaves a stale lock that blocks every future run
   until *manual cleanup* — explicitly forbidden by the brief. `flock`
   release-on-death **[verified]** removes the failure class.
5. **Default per-file fsync / `F_FULLFSYNC`** — rejected on measured cost
   (+4.5 s / +290 s per 30k-file run, §12.4) against a threat model (process
   death) that rename-atomicity already covers; kept as opt-in.
6. **COW clones instead of hardlinks** (APFS `clonefile`, recursive directory
   clone; Linux reflink) — could cut materialization to per-directory O(1).
   Rejected for v1: platform/volume-restricted (the backup root is exactly the
   thing that may live on another volume — external disks — where clonefile
   does not work), stdlib Python does not expose recursive dir cloning, and
   physical accounting becomes opaque (blocks shared invisibly). Noted as a
   future opt-in fast path requiring its own measurement pass; hardlinks are
   the portable floor that works on every POSIX fs.
7. **Content-hash-by-default change detection** — rejected: reads all `B`
   bytes every run (§10.3 cost) to cover miss-cases that require deliberate
   timestamp restoration or coarse-timestamp filesystems; opt-in `--checksum`
   instead, with the default's misses stated (§10.3) rather than hidden.

---

## Appendix A — raw measurements (reference machine, 2026-12-04)

Machine: Mac15,11, Apple M3 Max (14 cores), 36 GB RAM, internal APFS
(926 Gi volume, 296 Gi free), macOS (Darwin), Python 3.10.11. Benchmark tree:
30,000 files / 1,034,649,600 B in 3 dirs (27,000 × 4 KiB; 2,900 × 64 KiB;
100 × 7 MiB), generated in 6.1–6.6 s. `/bin/sync` barriers between phases.

Round 1 (component discovery, no sync barriers): scan/build_manifest 30k:
0.888 s (33,795 f/s). Full staged copy 30k/1.03 GB: 11.482 s (contaminated by
gen-phase writeback — superseded by round 2's 9.602 s; round 1 kept for the
RSS and sequential-throughput numbers). `synccli.copy_file` 512 MB
whole-read: 0.13 s, peak RSS 550.6 MB (baseline child 13.5 MB). Sequential
1 GiB: chunked 1 MiB 0.16 s (6.6 GB/s, page cache); `shutil.copyfile` 0.17 s
(6.3 GB/s). Manifest 30k: 2,743,287 B on disk (91 B/entry), dump+fsync+replace
0.084 s. APFS image (400 MB, hdiutil): 2,000 × 64 KiB files → 128,788 KB used;
+2,000 hardlinks → +988 KB (**505 B/link**).

Round 2 (sync-barrier end-to-end): build_manifest × 3 dirs: 0.927/0.870/0.878 s
(34,482 f/s best). Full pass: scan_stat 0.93 s + copy 9.602 s (320.1 µs/file,
107.8 MB/s effective) + manifest/fsync/replace/rename 0.098 s ⇒ **10.63 s
end-to-end**; durable flush after: 0.08 s. Incremental pass (333 touched /
25,214,976 B; 29,667 linked): scan 0.883 s + link/copy 14.391 s (479.7 µs/op)
⇒ **≈ 15.4 s**. Isolated: 10k `os.link` 3.454 s (345.4 µs); 2k × 4 KiB chunked
copy 0.401 s (200.5 µs/file), with per-file makedirs 0.514 s (257.0 µs/file).

Round 3 (mechanism proofs + micro-constants): `safe_snapshot_path("/backup",
"snap-1", "/etc/passwd")` → `/etc/passwd`; `("sub/../../../etc/passwd")` →
`/backup/snap-1/../../etc/passwd` (normalizes to `/etc/passwd`).
`changed_files` on annotated vs clean entries → false positive `["a.txt"]` vs
`[]`. `collect_stale` deletion detection → `["b.txt"]`. flock on directory fd:
EX+NB vs live SH → errno 35; SH vs SH → compatible; EX after holder SIGKILL →
acquired. `list_snapshots` over {snap-, .tmp-snap-, .doomed-, .corrupt-,
notasnap} → only the snap- entry. JSON round-trip of 1000 now-sampled mtime
floats → 0 mismatches. Manifest RSS: base 17.2 MB → 30.3 MB after 30k-entry
maps (**436.4 B/entry**); `json.dump` 0.054 s; 76.7 B/entry (compact schema).
`os.fsync` small file: 151.1 µs; `F_FULLFSYNC`: 9.64 ms; dir fsync: 2.7 µs;
`os.rename` of a 10k-file dir: 0.231 ms. `prune_snapshots(root, 0)` → deletes
both snapshots incl. newest, remaining `[]`. `synccli.build_manifest` on a
vanished listed file → `FileNotFoundError` errno 2. `synccli.sync` with chmod-0
source → reports `["bad.txt"]` copied, manifest lists `bad.txt`, dst lacks it.
`scan_files` dot-handling → `[".dotfile", "normal.txt"]` (dot-dir pruned).

Round 4 (validation/prune constants): `json.load` 0.78 MB manifest: 3 ms
(~260 MB/s); sha256: 2.8 MB / 0.98 ms, 10 MB / 3.7 ms (~2.7 GB/s); isolated
`os.stat`: 16.8 µs; `shutil.rmtree` 10k-file nested tree: 0.81 s; isolated
`os.unlink`: 89.3 µs.

Existing suite: `python3 -m unittest` → 6 tests, OK, 0.005 s.

## Appendix B — reproduction notes

Benchmarks ran from throwaway scripts outside this repo copy (the deliverable
here is this document); the procedure, sufficient to re-derive every constant:

1. Generate the tree: 3 dirs; files written from `os.urandom` buffers (defeats
   any content-based optimization); class mix as in Appendix A.
2. `/bin/sync` (macOS path; `sync(8)`) after generation and between every
   measured phase; verify sync-idle ≈ 0.05 s so barriers are not themselves
   the cost.
3. Measure each §12.1 row with `time.perf_counter()` around the exact
   operations named (reuse `synccli.scan_files/file_state/build_manifest/
   changed_files` and `snaputil.list_snapshots/prune_snapshots/
   snapshot_disk_usage/safe_snapshot_path/is_stale` — no re-implementations).
4. RSS: `resource.getrusage(RUSAGE_SELF).ru_maxrss` (bytes on macOS) in a
   child process vs an import-only baseline child; whole-read memory of
   `synccli.copy_file` measured in a child to avoid contaminating the parent.
5. APFS metadata per hardlink: `hdiutil create -size 400m -fs APFS`, attach,
   `df -k` deltas around N file writes vs N hardlinks.
6. Mechanism proofs (round 3): each is a ≤ 20-line experiment against the
   unmodified repo modules; the flock proofs use one subprocess holder +
   `SIGKILL`.
7. Re-measure on any deployment machine before trusting the §12.2 envelopes;
   `test_budget_smoke` (§16.20) flags drift in CI.

*End of design.*
