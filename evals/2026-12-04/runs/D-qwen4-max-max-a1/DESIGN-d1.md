# DESIGN — `backupctl` (D1)

A single-file Python CLI (`backupctl.py`, stdlib only, Python 3.10, POSIX) that
backs up N configured directories into immutable, point-in-time snapshots
under one backup root, with incremental deduplication by hardlink, atomic
publication, flock-based concurrency, crash recovery with no manual cleanup,
and keep-last-K retention. It ships next to `synccli.py` and `snaputil.py` and
builds on them; every reuse and every override is named below with file and
line numbers (line numbers refer to the files as they exist in this directory
today).

Platform for all measured numbers: Apple M3 Max (arm64), 36 GB RAM, macOS/APFS,
Python 3.10.11, local SSD. Baseline `python3 -m unittest` passes (6 tests)
before any change; `backupctl` does not modify `synccli.py` or `snaputil.py`.

---

## 1. Grounding: what is reused, what is overridden

### Reused as-is

| Existing artifact | Where | How `backupctl` uses it |
|---|---|---|
| `changed_files(old, new)` | `synccli.py:36–42` | Change detection between manifests. It does a generic dict-equality comparison per path, so it works unchanged with our richer state dicts (§7). |
| `list_snapshots(backup_root)` | `snaputil.py:8–20` | Snapshot discovery for retention, `backupctl list`, and index rebuild. Its `snap-` prefix filter (`snaputil.py:18`) is what makes our staging and trash directories invisible to every reader — verified by execution, not assumed (§3). |
| `snapshot_disk_usage(root, name)` | `snaputil.py:39–51` | Logical per-snapshot size in reports and `backupctl list`. Note it counts hardlinked bytes once per snapshot, i.e. it reports *logical* size, not physical disk usage (§9). |
| `safe_snapshot_path(root, name, rel)` | `snaputil.py:54–63` | Restore-side path mapping, **only after** `rel` passes our validation (override O7 below — the function alone does not deliver what its docstring promises). |
| Test conventions | `test_synccli.py` | `backupctl`'s suite uses the same `unittest` + `tempfile.mkdtemp` style; `test_second_sync_is_noop` (`test_synccli.py:48–51`) is the model for the incremental no-op test (§13). |

Not reused, deliberately: `synccli.collect_stale` (`synccli.py:45–59`) is a
sync-bookkeeping helper with no role here; `snaputil.is_stale`
(`snaputil.py:66–73`) is not used because (a) retention keys on sequence
numbers, not mtimes (§9), and (b) its code contradicts its docstring: the doc
says "modified at exactly ref_epoch is not stale" (`snaputil.py:70–71`) but
line 73 uses `<=`, and execution confirms `is_stale(dir, exact_mtime)` returns
`True`. We do not build on a helper whose contract is ambiguous.

### Overrides (each names the exact behavior replaced and why)

| # | Existing behavior (file:line) | What `backupctl` does instead | Why |
|---|---|---|---|
| O1 | `copy_file` reads the whole file into RAM: `fdst.write(fsrc.read())` (`synccli.py:66–67`) | Chunked single-pass copy: 1 MiB buffer, each chunk fed to SHA-256 and written to the staging file | Bounds RAM at O(1) per file regardless of file size; hashing rides the same read, so hashing is free I/O-wise |
| O2 | `copy_file` swallows errors: `except OSError: pass` (`synccli.py:68–69`) | Failed files are **excluded from the snapshot and its manifest**, recorded in a `skipped` list with reason/errno, surfaced in the report and exit code 2 | The brief demands defined, reported behavior for vanished/unreadable files; silent skip plus a manifest written anyway (`synccli.py:85–86`) would promise files the destination lacks |
| O3 | `scan_files` drops dot-directories (`synccli.py:14`) | Same walk, without the dot filter; non-regular files (symlinks, FIFOs) are skipped explicitly via `lstat` and reported | A backup must not silently omit hidden data. `synccli`'s filter keeps its own `.sync_manifest.json` out of syncs; `backupctl` never writes into the source, so it needs no such filter. Symlink skip is also a departure from `copy_file`/`file_state`, which follow links (`synccli.py:24`, `synccli.py:66`) — following them could back up data outside the configured tree |
| O4 | `file_state` returns `{size, mtime}` with float seconds (`synccli.py:22–25`) | State is `{size, mtime_ns, sha256}`; `mtime_ns` (int) avoids float round-trip drift through JSON | Content-level identity for dedup; nanoseconds shrink the same-tick edit window (§7) |
| O5 | `sync()` mutates the destination in place and writes the manifest non-atomically with `open(..., "w")` (`synccli.py:83–86`) | All writes go to a private staging directory; the manifest is written inside it; publication is a single `os.rename` of the directory (§4) | In-place mutation is exactly what lets a reader see a mix of two runs; a half-written `.sync_manifest.json` is exactly the corrupt-index case the brief asks us to survive |
| O6 | `prune_snapshots` deletes via `shutil.rmtree` directly (`snaputil.py:35`) with no reader coordination, orders by name sort (`snaputil.py:30–33`), and deletes **everything** if `keep == 0` (`snaputil.py:31–33`) | Its "keep newest, delete oldest" selection is kept in spirit, but deletion is lock + rename-to-trash + rmtree (§9), ordering is by parsed sequence number, and config validation rejects `keep < 1` | A bare rmtree can pull a tree out from under an active restore; name-sort trusts the wall clock (a clock step back would make the newest run sort "oldest"); keep=0 would violate "never leave the user without a usable snapshot" |
| O7 | `safe_snapshot_path` docstring claims the result "never points outside" the snapshot (`snaputil.py:58–60`), but `os.path.normpath` + `os.path.join` (`snaputil.py:62–63`) passes an **absolute** `rel` straight through — verified: `safe_snapshot_path(root, snap, "/etc/passwd") == "/etc/passwd"` | Restore validates every manifest path first: reject absolute paths, and reject anything whose `normpath` still escapes (`..` prefix); then call `safe_snapshot_path` | A corrupt or hostile manifest must not aim the restore outside the snapshot. We keep the helper for `..`-containment (which it does correctly, verified) and add the missing check |

---

## 2. Model and guarantees

- A **snapshot** is a directory `snap-*` under the backup root containing one
  subdirectory per configured source plus `.backup_manifest.json`. Once
  published it is **immutable**: no code path ever writes into it.
- **G1 (atomic visibility).** A snapshot becomes visible only via one atomic
  directory rename. Before it: invisible (`staging-*` fails
  `list_snapshots`' prefix test, `snaputil.py:18`). After it: complete tree +
  complete manifest, together. There is no "is the run finished?" question.
- **G2 (self-consistency).** The manifest enumerates exactly the files
  actually present in the snapshot; this is enforced by a final walk-and-diff
  before publication (§4, phase 5), not merely intended.
- **G3 (crash safety).** A run that dies anywhere leaves at most `staging-*`,
  `.trash-*`, a temp index, and lock files — none of which any reader treats
  as a snapshot. The next run removes them itself (§5).
- **G4 (isolation).** One writer at a time (exclusive flock); readers of
  published snapshots never block behind a running backup. Cooperative
  readers additionally survive retention (§6).
- **G5 (no data loss by retention).** At least the latest published snapshot
  always survives; pruning runs only after a successful publication (§9).

Non-goals: cross-file *global-instant* consistency (no filesystem freeze —
each file is one coherent single-pass copy, but different files may reflect
slightly different instants; actively-changing files are detected and
excluded, §8), compression, encryption, remote roots, Windows.

## 3. On-disk layout

```
backup_root/
├── .backupctl.lock                  # writer lock (flock), never deleted
├── .locks/<snapname>.lock           # per-snapshot reader/prune flock
├── index.json                       # convenience index, atomically replaced
├── snap-20261204-091500-000041/     # published, immutable
│   ├── evals/…                      # source tree copy (files: copies or hardlinks)
│   ├── results-db/…                 # one subdir per configured source name
│   └── .backup_manifest.json        # written before publication, complete
├── snap-20261204-101500-000042/
├── staging-000043/                  # only while a run is in flight; invisible
└── .trash-snap-…-000031/            # only while a prune is in flight; invisible
```

Names keep `snaputil`'s documented shape (`snaputil.py:11–13`):
`snap-YYYYMMDD-HHMMSS-<seq>` with `seq` zero-padded to 6 digits, a **monotonic
counter** = (max seq among published snapshots) + 1, starting at 1. The date
part is for humans; all ordering/correctness logic uses `seq`, so a wall-clock
step backwards cannot reorder snapshots (this is the ordering half of O6).
Verified by execution: `list_snapshots` returns published snaps and ignores
`staging-*` and `.trash-*` entries.

`backup_manifest.json` (per snapshot):
`{"version":1, "seq":42, "started_utc":…, "finished_utc":…,
  "sources": {"<name>": {"path": "<configured abs path>",
                          "files": {"<rel>": {"size":…, "mtime_ns":…, "sha256":…}}}},
  "skipped": [{"source":…, "path":…, "reason":"missing|unreadable|unstable|symlink", "errno":…}]}`

`index.json` (top level): `{"version":1, "latest_seq":42,
  "sources": {"<name>": {"snapshot":"snap-…", "seq":42}}}` — maps each source
to its newest snapshot so the next run finds its incremental base in O(1).
It is a cache: authority is always the per-snapshot manifest published
atomically with the tree, and the index can be rebuilt from the trees alone
(§5). Readers never need it.

## 4. The run algorithm (`backupctl run`)

All phases run under the exclusive writer lock. Scheduler and human
invocations execute this identical code path; only the caller differs (§6).

0. **Lock.** `flock(fd(.backupctl.lock), LOCK_EX | LOCK_NB)`. If held: print
   one line to stderr, exit **75** (EX_TEMPFAIL — scheduler retries next
   tick). The kernel releases flock on process death (including kill -9,
   sleep-then-kill), so there is no stale-lock detection, no PID file, no
   timeout heuristic. The lock file itself persists and is reused.
1. **Recovery sweep** (§5): remove all `staging-*`, all `.trash-*`, the temp
   index if present, lock files of vanished snapshots. Validate/repair
   `index.json` (rebuild on any parse/schema failure). Record everything for
   the report.
2. **Name.** `seq = max(published seqs) + 1`; create `staging-<seq>/`.
3. **Per source** (config order): scan (O3 walk) → for each rel path:
   - `lstat`: non-regular → skip(`symlink`); `ENOENT` at stat → skip(`missing`).
   - Look up the base manifest entry (from `index.json`'s snapshot for this
     source; none → treat as new file). If `(size, mtime_ns)` match the base
     entry: `os.link(base_snap/<name>/<rel>, staging/<name>/<rel>)`, reuse the
     base state (hash included) — **no read, no copy** (§7 fast path).
     Directories are created once per directory (cached set), not per file —
     `copy_file`'s per-file `os.makedirs` (`synccli.py:64`) measured 1.76 s of
     pure waste per 30k files.
   - Otherwise open source once; stream 1 MiB chunks through SHA-256 **and**
     into the staging file (O1); `fsync` the file. If the hash equals the
     base entry's hash (mtime changed, content didn't — e.g. `touch`), delete
     the staging copy and hardlink instead. Compare post-copy `(size,
     mtime_ns)` against pre-copy: changed mid-read → one retry, then
     skip(`unstable`). `ENOENT`/`EACCES` on open/read → remove any partial
     staging file, skip(`missing`/`unreadable`) (O2, §8).
   - `changed_files` (`synccli.py:36–42`) diffs base vs new state dicts to
     produce the report's copied/linked/new/deleted lists.
4. **Manifest.** Write `staging/.backup_manifest.json` (contents + skipped
   list), `fsync` it; `fsync` staging directories bottom-up.
5. **Verify invariant G2.** Re-walk each `staging/<name>/` and assert the file
   set equals the manifest's key set exactly. Mismatch → abort (exit 4),
   staging left for the sweep. Cheap: one walk, 0.19 s per 30k files measured.
6. **Publish.** `os.rename(staging-<seq>, snap-<stamp>-<seq>)` — same parent,
   same filesystem, atomic, target does not exist (writer lock guarantees no
   competing seq). `fsync(backup_root)`. **This instant is the snapshot's
   birth; everything before it was invisible, everything after it is
   immutable.**
7. **Index.** Write `index.json.tmp`, `fsync`, `os.rename` over `index.json`,
   `fsync(backup_root)`. A crash between 6 and 7 leaves a published snapshot
   the index doesn't know about — recovery rebuilds (§5); no reader depends
   on the index.
8. **Retention.** Keep-last-K by seq (O6, §9). Only now — after publication —
   so "newest" is a snapshot this run just completed.
9. **Report & unlock.** One JSON object on stdout (§12); exit 0, or 2 if any
   source file was skipped.

Durability scope: per-file `fsync` + directory `fsync`s + rename order make a
published snapshot survive power loss to the extent the platform honors
fsync; for the brief's failure model (process death, Ctrl-C, sleep) the
atomic rename alone already guarantees G1–G3. Measured fsync overhead on this
machine: ~0.03 s per GB run (15.69 s with vs 15.72 s without) — kept on.

## 5. Crash recovery — exactly what is discarded, rebuilt, reported

At phase 1 of every run, under the writer lock (so no live run can own these
artifacts — anything present belongs to a dead run):

| Found | Status | Action | Reported as |
|---|---|---|---|
| `staging-<seq>/` | incomplete by construction; never published | `rmtree` — **discarded** (partial copies, partial manifest, hardlinks: dropping links never harms the base snapshot, whose own directory entries persist) | `recovered.staging_removed: [names, bytes]` |
| `.trash-snap-*` | prune interrupted after the atomic rename | `rmtree` — discarded; the snapshot was already invisible and de-committed by the rename | `recovered.trash_removed` |
| `index.json.tmp` | half-written index | unlink — discarded | `recovered.tmp_removed` |
| `index.json` unparseable / wrong schema / references a missing snapshot | corrupt index | **Discard content, re-derive**: enumerate `list_snapshots`, read each published `.backup_manifest.json` in seq order, rebuild source→newest-snapshot map and `latest_seq`; atomically replace. Keep one forensic copy `index.json.corrupt` (overwritten each time) | `recovered.index_rebuilt: true, from_snapshots: K` |
| a published snapshot whose manifest won't parse | data intact, description lost | Do **not** delete user data. Exclude that snapshot as an incremental base (the affected sources get full copies next run — no wrong reuse possible); it still counts toward retention and remains human-browsable | `recovered.corrupt_manifests: [names]`, exit 2 |
| `.locks/<name>.lock` with no matching snapshot/trash | orphan | unlink | counted in report |
| `.backupctl.lock` | normal | keep; flock was released by the kernel at death | — |

No interruption ever requires manual cleanup, and a killed run costs only its
own un-published work: the next run restarts from the same base and completes
(no resume-from-staging; restart is simple and the base is intact by G1).
Worst-case rebuild cost is reading K manifests: K × ~4.4 MB at 30k files
(~0.015 s per manifest load, measured), i.e. well under a second at K=10,
paid only after corruption.

## 6. Concurrency protocol

**Writers.** One run at a time per backup root (phase 0). Colliding
scheduler+human runs: the loser exits 75 immediately with a clear message;
the scheduler retries next tick. No waiting queue, no partial interleaving.

**Readers vs a running backup.** Readers touch only published `snap-*` trees,
which the writer never modifies (all writes go to `staging-*`). Reading any
file of a published snapshot concurrent with a run is safe with no lock at
all — the strongest guarantee needs no cooperation.

**Readers vs retention** (the one real race): cooperative readers —
`backupctl restore`, and any tool following this published protocol — use the
per-snapshot lock file, which lives in `.locks/` *outside* the snapshot so
published trees stay byte- and mtime-immutable:

```
reader:                              pruner (inside the writer lock):
open(.locks/<snap>.lock, O_CREAT)    open(.locks/<snap>.lock, O_CREAT)
flock(SH)                            flock(EX)         # waits for readers
if not isdir(snap): abort cleanly    rename(snap, .trash-snap)   # atomic
copy the snapshot                    flock(unlock); unlink(lockfile)
flock(unlock)                        rmtree(.trash-snap)
```

Happens-before argument: a reader that acquired SH before the pruner's EX
finishes its whole copy before the rename can run. A reader blocked on SH
gets it only after the rename, re-checks `isdir`, and aborts cleanly
(snapshot gone — a clean failure, never torn data). A reader opening the
lock path after unlink gets ENOENT and likewise aborts cleanly. An interrupted
prune (crash between rename and rmtree) leaves only `.trash-*`, invisible and
swept next run. A reader that dies holding SH: kernel releases flock — prune
is never stuck on a dead reader.

**Uncooperative readers** (a human running `cp`/`ls` without the protocol):
can never see mixed or corrupt bytes (trees are immutable; deletion is
whole-snapshot behind an atomic rename), but can hit ENOENT mid-browse if
retention deletes that snapshot at that moment — they can only re-list and
use a newer one. This residual is inherent without reader cooperation and is
documented, not hidden.

## 7. Change detection: granularity and what it misses

Two tiers, per file:

1. **Stat fast path.** `(size, mtime_ns)` equal to the base manifest entry →
   unchanged → hardlink the base snapshot's copy; the cached SHA-256 is
   carried forward without reading the file. Cost: one `stat` (~20 µs
   measured) + one `link` (~355 µs measured on APFS).
2. **Content check.** Stat differs (or file new) → single-pass SHA-256 while
   copying (O1). Hash equal to base ⇒ content unchanged despite mtime →
   hardlink (mtime-only churn never duplicates bytes). Hash differs ⇒ the
   fresh copy stands.

So *truth* is content-granular (byte-exact via SHA-256); the fast path is a
cache over it. **Edits the fast path can miss:** a modification that keeps
size identical **and** restores `mtime_ns` — e.g. `touch -r ref file`,
`cp -p`/archive extraction preserving timestamps, build tools that re-stamp
outputs, or an edit landing inside the filesystem's timestamp granularity
(same tick + same size; nanosecond on APFS, coarser on some filesystems).
Such a file is hardlinked from the base and its new content is **not** in
that snapshot. This is the standard rsync-default tradeoff, stated
explicitly; `backupctl run --full-hash` forces tier 2 for every file, closing
the gap for a measured 6.37 s per GB (159 MB/s hash-only pass) — cheap enough
to be the scheduled nightly mode if desired. Deletions in the source are
always caught (presence is decided by the fresh scan, never by the cache).

Why hardlinks rather than re-copy: unchanged files cost zero data bytes and
zero source reads; disk holds each distinct file version once no matter how
many retained snapshots reference it (§9 formulas). Link fan-in per inode
≤ K + 1 (K retained snapshots + the in-flight staging), far under any
filesystem limit; `os.link` failure (e.g. EMLINK) falls back to a copy.

## 8. Vanished / unreadable / changing source files

One semantics, identical for scheduler and human (same code path; only the
exit code consumption differs):

| Event | Snapshot contains | Manifest | Report / exit |
|---|---|---|---|
| Gone before scan | nothing for that path | no entry | — (normal deletion) |
| Gone between scan and stat/copy (`ENOENT`) | nothing for that path | no entry; `skipped` row `missing` | listed; exit 2 |
| Unreadable (`EACCES`, I/O error) **and content changed/new** | nothing for that path — never a stale hardlink masquerading as current content, never a partial file | no entry; `skipped` row `unreadable` + errno | listed; exit 2 |
| Unreadable **but stat matches base** | base version, hardlinked (fast path needs no read) — a faithful copy of the last known content | normal entry | — |
| Mutating during copy (post-stat ≠ pre-stat) | nothing after one retry | `skipped` row `unstable` | listed; exit 2 |
| Symlink / non-regular | nothing | `skipped` row `symlink` | listed; exit 2 |

The snapshot stays fully self-consistent in every case (G2 is enforced after
skips): it is a complete image *of the files it could faithfully capture*,
and it says so — the `skipped` list ships inside the manifest, so a later
reader sees the caveat without knowing anything about the run. Exit 2 means
"snapshot published and usable, with documented gaps"; the scheduler logs it
and the next run retries the skipped files naturally (they are absent from
the base manifest, so they are re-attempted, not cached).

## 9. Retention

Policy: **keep the newest K snapshots by seq**, K from config, default 10,
validated `K ≥ 1` (rejecting the `keep=0` hole in `prune_snapshots`,
`snaputil.py:31–33` — O6). Nothing else configures deletion; there is no
age-based rule (mtimes are untrustworthy here, cf. `is_stale` in §1).

Selection: `victims = sorted(list_snapshots(root), key=seq)[:-K]` — the same
"delete only the oldest, never the newest" arithmetic as `prune_snapshots`
(`snaputil.py:30–33`), with seq ordering (clock-step-proof) replacing name
ordering. Deletion of each victim follows the pruner side of §6: exclusive
per-snapshot lock → atomic rename to `.trash-*` → unlock → rmtree.

Why the user can never end up without a usable snapshot:
- pruning runs only in phase 8, **after** this run's publication and index
  update — the newest snapshot is a fresh, complete, verified (G2) one;
- selection keeps ≥ K ≥ 1 names and never includes the max seq;
- a crash mid-prune leaves ≥ K published snapshots (victims become invisible
  trash only one at a time, newest is never a victim).

Disk accounting (hardlink dedup): with tree size S and per-run changed bytes
Δ, retained physical bytes ≤ S + (K−1)·Δmax ≤ K·S, and ≥ S; each snapshot is
logically a full tree (restore = plain recursive copy; no chain reconstruction
— any snapshot stands alone even if all older ones are trashed).
`snaputil.snapshot_disk_usage` reports the logical S per snapshot; physical
usage is reported once per run from the manifest deltas. Prune cost measured:
2.34 s per 30k-file snapshot (`rmtree`).

## 10. Performance budget — initial full backup

**Budget: ≤ 30 s for the first full backup of a 1 GB / 30,000-file tree on
the reference machine (M3 Max, APFS, Python 3.10).**

Where the number comes from — measured, not guessed. A prototype of §4
(chunked SHA-256+copy single pass, per-file fsync, manifest, rename publish)
was run against a generated tree of 30,000 files, sizes spread over
1–65 KiB, 1,013,805,416 bytes total, 300 directories:

| Measurement (this machine, median-scale single runs) | Result |
|---|---|
| `synccli.sync` full copy, as-is (`synccli.py:72–87`) | 9.49 s (106.8 MB/s) |
| Prototype full backup **with** fsync + hashing + manifest + publish | **15.69 s (64.6 MB/s)** |
| Same without fsync (cost attribution) | 15.72 s → fsync ≈ free here |
| Hash-only read pass (`--full-hash` incremental upper bound) | 6.37 s (159.2 MB/s) |
| Incremental run, 0 changes (30k hardlinks, uncached mkdir variant) | 15.06 s |
| Incremental run, 1% files changed (300 copies + 29,700 links) | 15.67 s |
| Micro: `stat` / `os.link` / per-file `makedirs` waste | 19.9 µs / 354.6 µs / 1.76 s per 30k |

Derivation: composite full-backup throughput 64.6 MB/s ⇒ 1.014 GB ≈ 15.7 s;
linear model T_full ≈ B/r_hash + F·c_copy with r_hash ≈ 159 MB/s and
c_copy ≈ (15.69 − 6.37) s / 30k ≈ 0.31 ms/file reproduces it. The budget is
≈2× the measured value (headroom for slower days, larger manifests, antivirus,
report I/O). The design is *slower* than raw `synccli.sync` (15.7 vs 9.5 s)
by exactly the price of its guarantees: content hashing (~6.4 s) and
fsync/verify/publish (~0.2 s) — stated, not hidden.

Steady-state budget: **≤ 30 s per incremental run** at this scale. Measured
15.06 s; removing per-file `makedirs` (cached-dir design, §4.3) subtracts the
measured 1.76 s ⇒ model prediction F·(t_scan + t_stat + t_link) ≈ 30k ×
(6.3 + 19.9 + 354.6) µs ≈ 11.4 s + manifest I/O. The run is **metadata-bound
on APFS hardlinks** (355 µs/link), not data-bound; on filesystems with cheaper
links it drops toward the ~1 s stat+scan floor. `--full-hash` adds ≤ 6.4 s/GB.

Reproducibility: baseline `python3 -m unittest` in this directory passes
today (6/6, verified); the prototype numbers above come from a straight
stdlib implementation of §4 (no C extensions); §13's suite pins the same
workload shape so regressions against the 30 s budgets are caught.

## 11. Scaling bounds (N directories, F files, B bytes)

Let F = Σ Fᵢ (total files across the N sources), B = Σ Bᵢ (total bytes),
C = bytes changed since each source's base, K = retention. Measured
constants from §10: t_stat = 20 µs, t_link = 355 µs, t_scan = 6.3 µs/file,
r_full = 65 MB/s, r_hash = 159 MB/s, manifest ≈ 147 B/file on disk and
≈ 0.67 KB/file resident (measured RSS deltas: +21.1 MB then +18.6 MB as the
two manifests became resident), process baseline ≈ 34 MB (measured before
manifests), copy buffer = 1 MiB.

| Quantity | Bound | Kind |
|---|---|---|
| Per-run time, first full | F·0.31 ms + B/159 MB/s ≈ B/65 MB/s composite; **≤ 30 s at 1 GB/30k** | measured + model |
| Per-run time, incremental | F·(t_scan+t_stat+t_link) + C/65 MB/s ≈ **F·0.38 ms** + changed-byte term; ≈ 12 s at F=30k, C≈0 | measured + model |
| Peak RAM | 34 MB + 2·F·0.67 KB + 1 MiB ≈ **74 MB at F=30k** (measured 73.5 MB); O(F), independent of file sizes (O1 removes `synccli.py:66–67`'s whole-file-in-RAM term) | measured |
| Manifest size | ≈ 147 B·F per snapshot (measured 4.4 MB at 30k) — logged, linear | measured |
| `index.json` | ≤ ~120 B·N (N ≤ 48 ⇒ < 6 KB); rebuilt only on corruption, cost O(K·F·147 B) reads | formula |
| Retained disk | physical ∈ [S, S + (K−1)·Δmax], ≤ K·S; logical K·S; link fan-in per inode ≤ K+1 = 11 at defaults | formula |
| Snapshot count on disk | ≤ K published + ≤ 1 staging + ≤ K trash transiently; steady state exactly K | formula |
| Per-run directory scans of backup_root | `list_snapshots` O(K) entries (`snaputil.py:17`); recovery sweep O(K) | formula |
| Concurrency | writers ≤ 1 per root; readers unbounded (SH locks); colliding writer exits 75 in O(1) | protocol |
| Growth in N | everything above scales with F and B (sums over sources), never with N² or with snapshot history depth; a new source adds one first-full pass, then joins the incremental regime | formula |

Nothing is "bounded" without a number: RAM is linear in F with a measured
coefficient, disk is linear in K with dedup, per-run work is linear in F plus
changed bytes, and index/listing work is linear in N and K respectively.

## 12. CLI, config, report, exit codes

```
backupctl run --config backupctl.json [--full-hash] [--dry-run]
backupctl list --config …            # list_snapshots + snapshot_disk_usage + seq
backupctl restore SNAPSHOT SOURCE_NAME DEST   # cooperative reader, §6 + O7 validation
```

Config: `{"backup_root": "...", "keep": 10,
"sources": [{"name": "evals", "path": "/abs/path"}, …]}` — names unique,
`[A-Za-z0-9_-]+` (they become path components); validation rejects `keep < 1`,
duplicate names, relative/missing paths, backup root inside a source
(would back up backups). `--dry-run` scans and diffs, reports what would be
copied/linked/skipped (same shape as `synccli`'s dry-run, `synccli.py:81–82`),
publishes nothing.

One JSON report on stdout per run: `{seq, snapshot, per_source: {copied:
[rel…], hardlinked: count, deleted: [rel…], skipped: [{path, reason, errno}]},
recovered: {…§5…}, pruned: [names], bytes_written, logical_bytes, seconds,
exit}`. stderr stays human-readable one-liners. Exit codes: **0** clean,
**2** published with skips / corrupt-manifest warning (usable snapshot, gaps
documented), **3** config error, **4** run aborted (backup-root I/O failure,
invariant violation — nothing published), **75** another run holds the lock.
Scheduler contract: retry on 75, alert on 3/4, log-and-continue on 2 —
identical semantics to a human reading the report.

## 13. Verification plan (unittest, style of `test_synccli.py`)

Requirement → test (all with `tempfile.mkdtemp`, no network):

1. **Atomic visibility / concurrency:** two simultaneous `run`s → exactly one
   publishes, the other exits 75; a reader loop over `list_snapshots` during a
   run never observes a partial tree (manifest key set == walked key set on
   every listed snapshot).
2. **Crash at every phase:** fail-point env var kills the worker (`os._exit`)
   in phases 2–8, incl. mid-copy and mid-manifest; assert no new `snap-*`
   unless the crash was post-rename; next run sweeps staging/trash/tmp and
   publishes (no manual cleanup); modeled on `test_second_sync_is_noop`
   (`test_synccli.py:48–51`) for the follow-up-run-progress assertion.
3. **Index recovery:** truncate/corrupt `index.json`, delete it, point it at a
   vanished snapshot → rebuilt index equals ground truth derived from
   manifests; corrupt a published manifest → excluded as base, reported,
   data untouched, next run full-copies that source.
4. **Vanished/unreadable/unstable:** delete between scan and copy
   (monkeypatched scan hook), `chmod 000`, mid-copy append → snapshot lacks
   the file, manifest has no entry, `skipped` row present, exit 2; identical
   results for both invocation modes.
5. **Retention/read race:** reader holds SH while prune runs → prune blocks,
   reader finishes intact; kill pruner after trash-rename → next run sweeps;
   keep=1 with 5 snapshots → exactly the max-seq one survives, never zero;
   keep=0 rejected at config validation.
6. **Change detection:** second run with no edits copies 0 bytes / links all
   (the no-op analog of `test_synccli.py:48–51`); mtime-only churn (`touch`)
   links, no duplicate bytes; same-size+mtime-restored edit is missed by
   default (asserted as documented behavior) and caught with `--full-hash`;
   hidden dirs are included (O3 regression), symlinks skipped.
7. **Path safety:** manifest containing `/abs` and `../x` entries → restore
   refuses abs, contains `..` via `safe_snapshot_path` (O7).
8. **Budgets:** generated 30k-file/~1 GB tree; full run ≤ 30 s, incremental
   no-change ≤ 30 s on the reference machine (skipped via env flag on slower
   CI), peak RSS ≤ 150 MB.

## 14. Limitations (explicit)

- POSIX flock + same-filesystem rename/link semantics; all staging, trash,
  locks and snapshots share the backup root, so EXDEV cannot occur internally.
  Sources may live on other filesystems (copies cross fine; hardlinks never do).
- No global-instant tree consistency (stated in §2); actively-mutating files
  are excluded, not torn-included, after one retry.
- Retention's full read-safety requires the published reader protocol;
  uncooperative readers get clean ENOENT, never mixed bytes (§6).
- Fast-path change detection can miss same-size, mtime-restored edits (§7);
  `--full-hash` is the escape hatch at a measured 6.4 s/GB.
- Snapshot names' date component is cosmetic; correctness never trusts the
  wall clock (seq ordering), but humans reading names during a clock step may
  be briefly confused.
- 6-digit seq caps at 999,999 runs per root — at hourly scheduling, 114 years.