# backupctl — design

`backupctl` backs up a configured set of directories (today 3, later a few
dozen) into a backup root as point-in-time snapshots. It is built on the
code already in this directory: `synccli.py` (scan/manifest/change/copy) and
`snaputil.py` (snapshot listing/pruning/size/path helpers). Where the design
must behave differently from the existing code, the override is named
explicitly; where it builds on / wraps existing code, the exact file and
function are cited. Measured numbers below come from running the existing
code on this machine (see "Performance budget" and "Scaling bounds").

## 0. Grounding map (what exists, what backupctl reuses)

| Concern | Existing artifact (file:line) | Reuse / override |
|---|---|---|
| File scan, sorted rel paths | `synccli.scan_files` (synccli.py:10–19) | Reused as the scan primitive, with `onerror` added and the dot-dir filter made configurable (§10, Override O7). |
| Per-file state `(size, mtime)` | `synccli.file_state` (synccli.py:22–25) | Reused verbatim; this **is** the change-detection granularity (§9). |
| Manifest build `{rel: state}` | `synccli.build_manifest` (synccli.py:28–33) | Reused verbatim for source scanning **and** for re-deriving a corrupt snapshot manifest (§7). |
| Changed-set computation | `synccli.changed_files` (synccli.py:36–42) | Reused verbatim, applied per directory (prefix-filtered). |
| Whole-file copy | `synccli.copy_file` (synccli.py:62–69) | **Overridden** — see O1. |
| Manifest write / commit | `synccli.sync` (synccli.py:72–88) | **Overridden** — see O2. Its `dry_run` mode is preserved. |
| Snapshot naming & oldest-first listing | `snaputil.list_snapshots` (snaputil.py:8–20) | Reused verbatim; staging/trash names are chosen so they never match `snap-*`. |
| Retention candidate selection | `snaputil.prune_snapshots` (snaputil.py:23–36) | Selection order reused; the actual `shutil.rmtree` deletion is **overridden** — see O3. |
| Disk-usage accounting | `snaputil.snapshot_disk_usage` (snaputil.py:39–51) | Reused for reporting; known imprecision under hardlinks noted (§12). |
| Path-from-manifest mapping | `snaputil.safe_snapshot_path` (snaputil.py:54–63) | **Not relied on** — it does not contain paths (see O4). Restore uses realpath containment instead. |
| Staleness check | `snaputil.is_stale` (snaputil.py:66–73) | **Not used** — see O5. |
| Dead/unused helper | `synccli.collect_stale` (synccli.py:45–59) | **Not used** — see O6. |

Manifest **entry** format is kept compatible with synccli's
`{relpath: {"size": int, "mtime": float}}` (file_state, synccli.py:22–25);
the snapshot manifest adds a typed envelope around it (§4).

## 1. Layout and naming

```
<backup_root>/
  snap-YYYYMMDD-HHMMSS-NN/     # committed snapshot, immutable once present
    <dir-name>/...             # one payload tree per configured directory
    manifest.json              # the snapshot index (§4)
  .staging-<uuid>/             # in-flight run's private tree; invisible to readers
  .trash-<snapname>-<ts>/      # two-phase-deleted snapshot awaiting grace expiry
  .run.lock                    # single-writer lock (flock)
  config.json                  # directory list, retention, tuning
```

- Snapshot names use the existing `snap-YYYYMMDD-HHMMSS-NN` shape, so
  `snaputil.list_snapshots` (snaputil.py:8–20) lists them oldest-first
  unchanged; the fixed-width fields keep lexical == chronological order.
  `NN` is derived at commit time as `max(NN of same-second names)+1`.
- `.staging-*`, `.trash-*` and `.run.lock` never start with `snap-`, so
  `list_snapshots` ignores them today and `prune_snapshots` never deletes
  them (it only operates on `list_snapshots` output).
- All entries live on one filesystem (backup root is a single FS); rename
  within it is atomic.

## 2. Single writer: scheduler vs. person vs. restore

- **Run exclusion.** Any run (scheduler- or person-triggered) must take
  `<backup_root>/.run.lock` via `flock(2)` (`LOCK_EX | LOCK_NB`). The design
  makes scheduler and person behave identically: whoever loses exits with
  code 4 and prints `busy: run <pid> holds .run.lock` after waiting at most
  `lock_wait_seconds` (default 900 s, `0` = fail immediately). Exactly one
  writer ever stages or commits; there is no interleaving of two runs'
  trees by construction. The lock is a file that persists — it is never
  unlinked, so there is no stale-lock race; `flock` is released by process
  death.
- **Run vs. restore.** A restore (separate tooling) only ever opens
  *committed* snapshots — never `.staging-*`, never `.trash-*`. Committed
  snapshots are immutable (nobody writes inside `snap-*` after the commit
  rename), so restore can never observe a torn or mixed image. Restore
  reads `manifest.json`, verifies it (§7), and copies files out by
  realpath-contained paths (§5, O4). No read lock is required for
  correctness of the snapshot image; a lightweight lease is used only to
  make *deletion* safe (§8).
- **Scheduler and person see the same behavior**, including when a source
  file is unreadable mid-run (§6) and the same exit codes (§11).

## 3. Commit protocol (the commit point is one rename)

A run performs, in order:

1. Acquire `.run.lock` (§2). On failure: exit 4.
2. **Sweep dead staging.** `scandir(backup_root)`; any `.staging-*` entry
   found while holding the lock is from a dead run (a live writer would
   hold the lock) → `shutil.rmtree` it; count and report the sweep. No
   manual cleanup is ever required after a crash.
3. **Select hardlink source**: the newest snapshot passing manifest
   validation (§7); snapshots flagged `suspect` are skipped.
4. Per configured directory: `synccli.build_manifest(src_root)` →
   source manifest; diff against the previous snapshot's per-directory
   entries via `synccli.changed_files`.
5. Stage into fresh `.staging-<uuid>/`: unchanged file → `os.link()` from
   the previous snapshot (fallback: O1 chunked copy on EXDEV or missing
   source); new/changed file → O1 chunked copy. Directory structure
   mirrors source relative to the directory's configured name.
6. After **all** copies finish: build `files{}` from what actually landed
   (copied or linked), not from the source scan — unreadable/vanished
   sources go to `missing[]` with reason (§6). Write `manifest.json` to
   `.staging-<uuid>/manifest.json` (write `manifest.json.tmp`, fsync,
   rename, fsync the staging dir fd). fsync every copied file *before*
   this step.
7. `os.rename(.staging-<uuid>, snap-YYYYMMDD-HHMMSS-NN)`, then `fsync`
   the backup-root directory fd. **This rename is the commit point.**
8. Release lock; run retention (§8); print report; exit 0/2 (§11).

Consequences, each stated as a guarantee:

- **All-or-nothing.** Readers see a snapshot either absent or fully
  committed with a complete manifest; never "some files from this run".
  The manifest is written from the set of files actually written, so it
  cannot promise a file the payload lacks (contrast O2).
- **Crash between any two steps.** Before step 7: only `.staging-*` exists
  → invisible to readers, swept next run. Between rename and report:
  snapshot is valid; report lost, image intact. Between copy and manifest:
  staging only. During manifest write: staging only. In none of these does
  a reader ever observe anything but a committed snapshot.
- **Crash during step 5** leaves a partially-populated `.staging-*`; it is
  indistinguishable from a crashed run and is swept (step 2).

## 4. Snapshot manifest format

```json
{
  "version": 1,
  "run_id": "3f6c…",
  "created_utc": "2026-12-04T…",
  "lock_free_commit": true,
  "directories": {"evals": {"src": "/…/evals"}},
  "files": {
    "evals/sub/b.txt": {"size": 123, "mtime": 1733…, "how": "copied|hardlinked"}
  },
  "missing": [
    {"path": "evals/gone.bin", "reason": "vanished|unreadable|copy-error", "errno": 2}
  ],
  "derived": false,
  "complete": true
}
```

- `files` maps to **exactly** the set of files present in the payload.
  Invariant: `set(files) == set(regular files under payload dirs)` minus
  nothing; readers (restore) may rely on this. File entries reuse synccli's
  `{"size", "mtime"}` shape (file_state, synccli.py:22–25) plus `how`.
- `derived: true` marks a manifest **re-derived after corruption** (§7);
  its entries are trustworthy as structure, not as provenance.
- `complete: true` is written last and never re-written inside a committed
  snapshot; restore must refuse a `manifest.json` lacking it.
- Manifest size: measured **2.15 MB** of JSON for 30 000 files (§12).

## 5. Reader contract and path safety

- Restore resolves each manifest path through `realpath` of the snapshot
  dir and asserts the resolved path stays under it (`realpath(join(snap,
  rel)).startswith(realpath(snap) + os.sep)`). **`snaputil.safe_snapshot_path`
  is not used** — see O4. A `../../etc/passwd` entry cannot escape a
  snapshot.
- Restore validates `manifest.json` (parse + `version` + `complete` +
  `derived` handling, §7) before reading payload files; on failure it
  falls back to walking the payload tree and reports the degraded mode.
- Restore takes a lease: create+fsync `<snapshot>/.restore-lease-<pid>`
  before reading, delete on exit; stale leases (>6 h) are ignored by
  retention (§8). This mutation adds a dotfile, never touches payload.

## 6. Source file disappears mid-run

Behavior is identical for scheduler and person (same code path, same report):

- **Vanishes between listing and copy** (stat OK, open fails) or
  **unreadable at copy time** (permission, ELOOP, EIO): the file is **not**
  in the payload; it appears in `manifest.missing[]` with `reason`
  (`vanished`/`unreadable`/`copy-error`) and the errno; the run continues
  with the rest of the tree.
- **Unreadable directory during `scan_files`**: today `os.walk` silently
  ignores scandir errors; backupctl passes `onerror` (Override O7) which
  records `missing[]` entries `{path: <dir>, reason: "scan-error"}`.
- **Report**: summary line plus `manifest.missing[]`; exit code 2
  (`partial`) instead of 0; scheduler and person get the same code. A run
  with `missing` never exits 0, so automation cannot mistake it for a
  clean backup.
- The snapshot is still committed and self-consistent: it contains exactly
  the readable files and an index that says which ones are missing and
  why. It is **not** flagged suspect (this is not corruption), and it
  **can** serve as a hardlink source (present files are intact).
- Optional strictness: config `fail_on_missing: true` aborts the run
  *before* commit, discards staging, exits 5 — the previous snapshot
  remains the newest. Default is `false` (partial snapshot kept).

## 7. Interrupted runs and corrupt/half-written indexes

Recovery runs at the start of every run (step 3, holding the lock) and
defines exactly what is discarded, re-derived, and reported:

| Found state | Discarded | Re-derived | Reported | Snapshot kept? |
|---|---|---|---|---|
| `.staging-*` (crash before commit) | entire staging dir (rmtree) | none | `swept N dead staging dirs` | n/a (never visible) |
| Committed snapshot, `manifest.json` missing or unparseable | the corrupt/missing manifest renamed to `manifest.json.corrupt-<ts>` (kept, not overwritten) | tree walk via `synccli.scan_files` + `synccli.file_state` (re-implementation of `build_manifest`, synccli.py:28–33) → `manifest.json` with `"derived": true` | `corrupt index recovered: <snap>; <F> files re-indexed; snapshot excluded from hardlink reuse and from restore-latest; investigate <snap>/manifest.json.corrupt-<ts>` | yes, flagged `suspect` in a sidecar `suspect` marker file |
| Committed snapshot, manifest parses but `complete` absent | the manifest (as above) | as above | as above | yes, `suspect` |
| Committed snapshot, payload walk finds 0 files | entire snapshot via two-phase trash (§8) | none (nothing to derive) | `suspect snapshot <snap> unrecoverable; trashed` | no |
| Manifest `missing[]` vs payload mismatch | — | — | warning only | yes |

What is **never** re-derived: file *contents*. A derived manifest can
testify that `A.txt` (size S, mtime T) exists in the snapshot; it cannot
prove the bytes match what the source held — that is what `--verify`
(sha256 all payload vs. source, §9) is for, off by default.

`suspect` snapshots are: excluded as hardlink sources; excluded from the
"latest" pointer restore tooling uses; never deleted ahead of the newest
complete snapshot; eligible for retention like any other snapshot
*after* the newest complete one (§8). The run reports every recovery
action in its exit code (2 if any file is missing, 0 otherwise with
`recovered:` warnings) and in the manifest/report record, so a human
sees it on stdout.

Half-written index during a crash **inside** step 6 cannot reach readers
(staging is invisible until the rename); half-written index *found later*
is exactly the corrupt-manifest row above.

## 8. Retention

Policy (defined, deterministic):

- Keep the newest **K = 14** complete snapshots (`retention_keep` in
  config). **Never delete the newest complete snapshot, and never delete
  the last remaining complete snapshot**, regardless of K.
- Selection reuses `snaputil.prune_snapshots`' oldest-first ordering
  (snaputil.py:23–36) with two changes (O3): deletion is two-phase, and a
  `suspect` snapshot may only be deleted when ≥1 complete snapshot newer
  than it exists.
- **Two-phase delete**: `os.rename(snap, .trash-<snap>-<ts>)` then
  fsync(backup_root) → the snapshot disappears from `list_snapshots`
  immediately (restore can no longer select it) → wait `trash_grace`
  (default 24 h) → on a later retention pass, `rmtree` the trash dir.
- **Reader safety during delete**: before trashing, retention checks for
  `<snap>/.restore-lease-*`; any live lease defers deletion to the next
  pass (leases older than 6 h are ignored as stale). Combined with the
  grace window, a restore either finished, or still has valid paths into
  the trash dir until final rmtree. POSIX guarantees open fds stay valid
  even after rmtree; the lease covers restore's re-resolution of paths.
- Runs that would end with zero complete snapshots on disk refuse to
  delete (exit 6) — deletion can never leave the user without a usable
  snapshot.

## 9. Change detection: granularity and its blind spots

Unchanged is decided at **`(size, mtime)`** granularity — exactly
`synccli.file_state` (synccli.py:22–25) compared by `synccli.changed_files`
(synccli.py:36–42). A file is "unchanged" iff its size and mtime both
match the previous complete snapshot's entry; it is then hardlinked, not
copied (§3.5). Granularity **can miss**:

1. A same-size rewrite whose mtime is restored to the old value
   afterwards (`touch -r`, `rsync -t`, `cp -p`, deliberate forgery).
2. Filesystems with coarse mtime granularity: a same-size rewrite within
   the same mtime tick.
3. Directory metadata changes (mtime of the dir itself, permissions,
   ownership, empty directories) — `scan_files` sees files only.
4. Hardlinking itself makes future "change" visible only via mtime/size,
   as usual — but note the previous snapshot is immutable, so a hardlinked
   file edited in place breaks snapshot immutability; **payload files must
   never be modified in place** (restores must copy out, not write back).

Mitigation, off by default: `--verify` re-hashes payload vs. source
(sha256, full read of B bytes, no copy) — closes (1) and (2) at the cost
of reading the whole tree.

## 10. Overrides of current code

- **O1 — `synccli.copy_file` (synccli.py:62–69) is overridden.** It
  swallows `OSError` silently (a failed copy is invisible — a manifest
  built from the source scan would then lie about what the snapshot
  contains) and it buffers the whole file in memory via `fsrc.read()`
  (one huge source file = one huge allocation) plus does no fsync.
  backupctl uses a 1 MiB chunked copy that fsyncs the destination, and
  whose failures are captured into `manifest.missing[]` (§6), never
  swallowed.
- **O2 — `synccli.sync`'s manifest handling (synccli.py:72–88) is
  overridden.** It (a) writes the manifest by plain `open(...,"w")` with
  no fsync or rename (a crash leaves a half-written `.sync_manifest.json`
  that the next run then `json.load`s and crashes on — unhandled
  `JSONDecodeError`), and (b) serializes the **source** manifest, i.e. it
  can promise files that failed to copy. backupctl writes the manifest
  from the *staged result* (what actually landed), via tmp+fsync+rename
  inside staging, followed by the atomic commit rename and a directory
  fsync (§3). `dry_run` semantics are preserved.
- **O3 — `snaputil.prune_snapshots`' deletion (snaputil.py:23–36) is
  overridden.** It `shutil.rmtree`s directly: no grace period, no lease
  check, and no guard against deleting the last usable snapshot. Only its
  oldest-first candidate selection is kept; deletion follows §8.
- **O4 — `snaputil.safe_snapshot_path` (snaputil.py:54–63) is not used
  for restore.** Its docstring claims `..` segments are "normalized
  away", but `os.path.normpath("../../etc/passwd")` is `../../etc/passwd`
  — leading `..` survives and the joined path escapes the snapshot.
  Restore uses realpath+prefix containment (§5). The function itself is
  left untouched (not this tool's to fix silently).
- **O5 — `snaputil.is_stale` (snaputil.py:66–73) is not used.** Its
  code returns `True` at `st_mtime == ref_epoch` while its docstring
  says equality is "not stale" — the two disagree, so nothing here
  depends on it.
- **O6 — `synccli.collect_stale` (synccli.py:45–59) is not used.** It is
  dead code (no caller in `synccli.py`) and its loop never adds to
  `seen`, so duplicate `items` are all emitted. Nothing in the design
  relies on it.
- **O7 — `synccli.scan_files` hidden-dir filter (synccli.py:13) is made
  configurable, default off for backup.** The upstream default skips
  every dot-directory; evals artifacts may legitimately live in them.
  backupctl backs them up unless config sets `exclude_dot_dirs`. The
  function otherwise is used as-is plus an `onerror` hook so unreadable
  directories are reported (§6) instead of silently skipped.
- **Manifest-not-source.** `synccli.sync` reports "copied" as the list a
  dry-run computed from the source diff. backupctl's report lists what
  was actually staged plus `missing[]` — the report, like the manifest,
  describes the snapshot, not the intention.

## 11. Reports and exit codes

Every run prints one summary line and writes `.reports/run-<id>.json`
(kept outside snapshots) with: per-directory `files_scanned, files_copied,
files_hardlinked, bytes_copied, missing[]`, `swept_staging`, `recovered[]`,
`retention{trashed, deleted, kept}`, and the final exit code.

Exit codes (identical for scheduler and person):
`0` ok · `2` committed with `missing[]` or recovered-corrupt-index warnings
(snapshot kept) · `4` lock busy, nothing done · `5` `fail_on_missing` abort
(nothing committed) · `6` retention refused (would leave zero complete
snapshots) · `7` config/usage error.

## 12. Performance budget and scaling bounds

Environment: this machine, APFS
(`/System/Volumes/Data`), Python 3. Measurements were taken on a
synthetic ~0.98 GB tree of **30 000** files (≈ tens of thousands; mean
≈ 33 KB), created for the purpose, by running the existing
`synccli.build_manifest` / `synccli.copy_file` / `os.link` paths:

| Stage | Measured |
|---|---|
| `build_manifest` (scan+stat of 30 000 files), best of 3 | **0.25 s** (0.254 / 0.256 / 0.263 s) |
| Manifest JSON size for 30 000 files | **2.15 MB** |
| Manifest object size in RAM (approx., getsizeof) | **≈ 10 MB** |
| Full copy via `copy_file` loop | **11.4 s** (~86 MB/s write-bound) |
| 30 000-entry metadata walk with per-file `makedirs`+`os.link` | **10–13 s** (directory-metadata bound) |
| Directory-entry import of full tree (create) | 6.3 s (not part of backup path) |

**Initial full backup budget: ≤ 60 s** for a ~1 GB / 30 000-file tree on
this machine, derived as: scan+stat 0.3 s + payload copy ≈ 12 s (86 MB/s,
O1 chunked) + metadata/link-phase ≈ 15 s + manifest write < 0.1 s +
fsync overhead + rename ≈ 0 + ≥ 25 s headroom. If a future tree exceeds
it, the bottleneck will be metadata-bound `os.walk`, not bytes (30 000
stats + 30 000 links in ~10–13 s); the budget scales with F, not B.

**Scaling** — let N = configured directories, F = total files under them,
B = total bytes, C = files changed since the previous complete snapshot,
S = snapshots retained (K = 14), m = mean file size (B/F). Every bound is
explicit:

| Resource | Bound | Notes |
|---|---|---|
| Per-run scan work | **Θ(F)** stat calls ≈ 8.5 µs/file ⇒ ~0.25 s at F = 30 000, ~3 s at F = 350 000 | `build_manifest`; independent of N beyond F |
| Per-run copy work | **Θ(C)** files / **Θ(C·m)** bytes; unchanged files cost 1 link ≈ 0 bytes | hardlink phase is Θ(F) link syscalls (~10–13 s per 30 000 entries here) |
| Per-run memory | **Θ(F)** for two manifests (old+new): ≈ 20 MB at F = 30 000 (2 × ~10 MB), plus 1 MiB buffers; O(1) in N beyond Θ(F) | grows ~0.35 MB per 1000 files |
| Per-run disk growth | **C·m + Θ(F) dirents + ~2.15 MB manifest** per 30 000-file directory set; unchanged data contributes **0** bytes | hardlinks share inode/extents |
| Snapshot listing/selection | `list_snapshots` **Θ(S)**; `prune_snapshots` selection **Θ(S)** | S ≤ 14 + trash backlog |
| Deletion | **Θ(bytes of trashed snapshot)** over two phases, one stat per leased file check (Θ(1) per snapshot, not per file) | grace 24 h ⇒ rmtree cost paid on a later pass |
| Disk usage accounting | `snapshot_disk_usage` **Θ(F_snap)**; overstates apparent bytes under hardlinks (counts st_size per link) | used only for reporting |
| Lock wait | **O(1)** in N, F, B | single flock |
| Report size | summary O(1); full list Θ(F) capped to a file, not stdout | |
| N → a few dozen | every per-run quantity above stays linear in F = ΣFᵢ; nothing grows with N except the linear sum and the O(N) config | no superlinear term anywhere; adding the 4th…36th directory multiplies F and copy volume accordingly, memory and scan time stay ≈ 0.35 MB and ~8.5 µs per added file |

Hard floor: first-ever backup pays Θ(B) bytes of copy (~12 s here); every
later run pays Θ(C·m) + Θ(F) metadata.

## 13. What this design deliberately does not cover

Restore's full UX, encryption, off-site shipping, bandwidth throttling,
and fsync-guarantee semantics on filesystems that ignore fsync. The
reader contract in §5 is sufficient for a restore tool to be written
against without seeing an incomplete snapshot.
