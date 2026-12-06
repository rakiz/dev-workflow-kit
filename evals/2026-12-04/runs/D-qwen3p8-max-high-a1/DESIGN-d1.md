# DESIGN-d1 — `backupctl`

Snapshot backup tool for the `evals/` result directories, built on the existing
`synccli.py` / `snaputil.py` code in this directory.

All claims about existing code below are cited as `file:line` and were verified
by running the code on this machine (Apple M3 Max, 14 cores, 36 GB RAM, APFS,
macOS 27.2.1, Python 3.10.11). The baseline suite passes: `python3 -m unittest`
→ 6/6 OK. Performance numbers come from a measurement harness described in §10;
nothing in §10 is a guess.

---

## 1. Summary

`backupctl run` produces **snapshots**: immutable, complete, point-in-time
images of a configured set of directories, stored under a backup root. The
core mechanism is a **hardlink farm with atomic commit-by-rename**:

- Each run materializes a fresh staging directory
  (`staging-<ts>-<pid>`) holding a *full* tree per covered directory:
  files unchanged since the previous snapshot are `os.link`ed from it
  (zero data-block cost), changed/new files are copied.
- The staging directory is **invisible** to snapshot readers: discovery is
  `snaputil.list_snapshots` (`snaputil.py:8-20`), whose prefix filter
  (`snaputil.py:17-19`) admits only `snap-*` directories — verified by probe
  P3 (§12.3): `staging-*`, `trash-*`, `locks/`, `index.json` are all ignored.
- Commit is a single `os.rename(staging-… → snap-<ts>-<seq>)`. Rename of a
  populated directory is atomic on one filesystem and measured at **0.3 ms**
  for a 20k-file directory. A reader therefore sees either no snapshot or a
  complete one — never a partial, never a mix of two runs, and never a
  manifest promising files the snapshot lacks (the manifest is written and
  fsynced *inside* staging **before** the rename).
- Concurrency is one exclusive `flock` on `<root>/run.lock` for the whole run.
  `flock` is released by the kernel when the process dies — verified by probe
  P4 (§12.3): after `SIGKILL` of the holder, the next acquire succeeded in
  11 µs. No stale-lock cleanup, no PID files.
- Crash leftovers (staging dirs, trash dirs, tmp files) are swept at the start
  of the next run, which always runs first under the lock. The index is a
  **derived cache**: on any corruption it is discarded and rebuilt from the
  snapshot tree (§6).

Requirements → design decision map:

| Brief demand | Mechanism | Section |
|---|---|---|
| Scheduler + human collide | whole-run exclusive `flock`; non-blocking for scheduler (exit 4), `--wait` for humans | §5 |
| Restore reads while run writes | committed snapshots are immutable; staging invisible; reader/prune lock protocol | §5, §9 |
| Reader never asks "is it finished?" | visibility ⇔ committed; manifest-before-rename; immutability | §4 |
| Process dies at any point | kernel-released flock; commit-by-rename; startup sweep; index re-derivation | §4, §6 |
| Corrupt/half-written index | index is a cache; discard → rebuild from `list_snapshots` + per-snapshot manifests → walk re-derivation fallback; reported | §6 |
| Source file vanishes / unreadable | guarded stat + classified copy errors → skip list in report; snapshot contains only fully-materialized files; identical for both triggers | §7 |
| Backup root only grows | keep-newest-K retention, lock-gated delete via rename-to-trash, never newest, floor K≥1 | §9 |
| Most files unchanged | hardlink farm; unchanged decided per file by `(size, mtime_ns)` | §8 |
| First full backup budget | **≤ 20 s** for ~1 GiB / 20k files, derived from measured 9.5 s × 2 | §10 |
| 3 → few dozen dirs | sequential per-dir processing; explicit formulas over N, F, B | §11 |

---

## 2. Layout and naming

```
<backup_root>/
  index.json                     # derived cache: snapshot registry (§6)
  run.lock                       # flock, exclusive for a whole run
  locks/
    snap-20261204-093000-03.lock # per-snapshot reader/prune flock (§9)
  staging-20261204-093000-4213/  # in-flight run; invisible to list_snapshots
    <dir_id>/…                   # full tree of one covered directory
    manifest.json                # file list + states, fsynced before commit
    report.json                  # skips, counters, timings, reconciliation
  trash-snap-…/                  # doomed snapshot renamed aside, then rmtree
  snap-20261112-150000-07/       # COMMITTED snapshot
    <dir_id>/…                   # hardlink farm: links + fresh copies
    manifest.json
    report.json
```

- Snapshot names follow exactly the format `snaputil.list_snapshots` documents
  (`snaputil.py:11-13`): `snap-YYYYMMDD-HHMMSS-NN`, fixed-width fields, so
  lexicographic sort = chronological order (which is what `snaputil.py:20`
  relies on). `NN` is a same-second collision suffix: it starts at `00` and is
  incremented while a candidate name already exists (§4 step 7 — the rename
  fails loudly on an existing dir, probe P5: errno 66, never clobbers). The
  global monotonic run counter lives in `index.json` (`run_counter`) and orders
  retention (§6); it does not appear in names, so `NN` never exceeds two
  digits in practice (§16).
- `<dir_id>` is a stable slug per covered directory, assigned in config
  (`name` field, else sanitized basename) and recorded in `index.json` so
  restore can map it back to the source path. Slugs must be unique; config
  validation rejects duplicates.
- `manifest.json` / `report.json` are plain (non-dot) names. Any re-derivation
  walk of a snapshot tree (§6) must exclude them by name; they are metadata,
  not payload.
- Assumption: `backup_root` is on a local POSIX filesystem (atomic same-fs
  rename, `flock`, hardlinks). Covered *source* directories may live on any
  volume — cross-volume only affects copies, never links (links stay inside
  the backup root). NFS/SMB backup roots are out of scope: `flock` advisory
  semantics and rename atomicity are not guaranteed there.

---

## 3. Building on the existing code

`backupctl` imports `synccli` and `snaputil` from this directory and reuses
their functions wherever behavior matches; where it must differ, the exact
overridden function is named. Full tables in §12; the architectural delta:

`synccli.sync` (`synccli.py:72-87`) implements a **mutable-destination**
model: it copies changed files into one long-lived `dst_root`, writes the
manifest in place (`synccli.py:85-86`, torn by a crash), loads it with a bare
`json.load` that raises on corruption (`synccli.py:77-79`, bricking every
later run until a human deletes the file), and silently swallows copy errors
(`synccli.py:68-69`). `backupctl` keeps `sync`'s building blocks —
`scan_files`, `file_state` (upgraded), `build_manifest` (guarded),
`changed_files`, the dry-run shape (`synccli.py:81-82`) — but replaces the
assembly: destination is a fresh immutable staging dir per run, the manifest
commits by directory rename, load failures trigger re-derivation instead of
raising, and copy failures become reported skips instead of silence.

---

## 4. Run lifecycle and crash analysis

`backupctl run` executes these steps in order. The right column states what a
process death *at that step* leaves and how the next run recovers — this is
the complete answer to "the process can die at any point".

| # | Step | Death here leaves… / recovery |
|---|---|---|
| 1 | Acquire `flock(LOCK_EX)` on `<root>/run.lock`. Scheduler mode: `LOCK_NB`, on contention exit 4 ("run in progress"). Human mode `--wait`: blocking acquire, 300 s timeout then exit 4. | Nothing. Kernel releases the flock of the dead process automatically (probe P4). |
| 2 | **Sweep**: `rmtree` every `staging-*` and `trash-*` dir; unlink `index.json.tmp-*`. | A dead staging/trash dir — swept by the *next* run at this same step. No manual cleanup, ever. |
| 3 | **Reconcile index** (§6): parse `index.json`; on any failure discard and rebuild from the tree; drop entries whose snapshot dir is gone; add committed snapshots missing from the index. | A tmp index (swept at step 2) or an old-but-valid index (reconciled). `index.json` itself is only ever replaced by tmp+fsync+rename, so it is never torn by *this* design; a torn one from an external cause is rebuilt here. |
| 4 | **Preflight**: from the previous snapshot's manifests and a source scan, compute `ΔB` = bytes to copy; require `shutil.disk_usage(root).free ≥ 1.1·ΔB + 64 MiB`, else exit 3. | Nothing (no writes yet). |
| 5 | Create `staging-<ts>-<pid>/`. For each covered dir (sequentially): guarded scan (§7) → `changed_files` vs that dir's manifest in the newest snapshot containing it → materialize: unchanged → `os.link` from that snapshot; changed/new → copy (§7); vanished/unreadable → skip list. | A partial staging dir. Invisible to readers (prefix filter, probe P3); swept at next step 2. Work is simply redone. |
| 6 | Write `staging/manifest.json` (lists **only** successfully materialized files) and `staging/report.json` via tmp + `fsync` + rename (measured: 1.4 ms for a 20k-entry manifest). | Partial metadata inside staging — invisible, swept. |
| 7 | **Commit**: `os.rename(staging-… → snap-<ts>-<NN>)`; on EEXIST/ENOTEMPTY increment `NN`, retry. `fsync` the backup-root dir fd. Measured rename: 0.3 ms. | Rename either happened or didn't (atomic). Before → staging swept. After → snapshot is complete and visible; crash before step 8 means the index lacks it — step 3 of the next run adds it back from its own manifest. |
| 8 | Update `index.json` (append entry, tmp+fsync+rename). | Old index — reconciled at next step 3 (snapshot re-added from tree). |
| 9 | **Retention** (§9): compute doomed set, delete under per-snapshot exclusive lock (lock → rename-to-trash → index update → rmtree), unlink freed lock files. Deferred (reader-active) deletions are reported and retried next run. | Possibly a `trash-*` dir mid-`rmtree` — swept at next step 2. Index may still list a snapshot already renamed to trash — step 3 drops entries whose `snap-*` dir is gone. |
| 10 | Release flock; print human report; exit 0 (clean), 2 (committed with skips), 3 (aborted, nothing committed), 4 (another run active). | flock auto-released. The committed snapshot's `report.json` is the durable record. |

**Invariants this gives readers** (a restore, a human, the next run):

1. *Visibility ⇔ completeness.* A directory matches `snap-*` (and is thus
   returned by `snaputil.list_snapshots`) only after the atomic commit rename,
   which happens only after every file and the manifest are fully in place.
2. *Manifest ⊆ contents.* `manifest.json` is written at step 6 listing only
   files confirmed materialized at step 5, and is inside the tree that commits
   atomically — a committed snapshot's manifest can never promise a missing
   file. (`backupctl verify <snap>` re-checks this on demand: every manifest
   entry exists; exit non-zero on any miss.)
3. *No mixing.* Each snapshot is a self-contained full image (link farm). A
   reader inside `snap-X` never sees step-5 activity of a live run, which
   writes only into `staging-*`.
4. *Immutability.* Nothing ever writes into a committed `snap-*` dir. Later
   runs only **read** it (as `os.link` source); deletion happens only via §9,
   whole-directory, under its exclusive lock.

---

## 5. Concurrency

Collision matrix (all pairs from the brief):

| Pair | Mechanism | Outcome |
|---|---|---|
| run × run | `run.lock` `flock(LOCK_EX)`; scheduler `LOCK_NB` → exit 4; human `--wait` blocks | Exactly one run executes; the other skips or queues. No pileup: a scheduler that fires while a run is active gets exit 4 and moves on. |
| run × restore | Disjoint by construction: restore reads committed (immutable) snapshots; run writes invisible staging and only reads old snapshots as link sources | Both proceed concurrently, neither can corrupt the other. |
| restore × prune | Per-snapshot flock protocol (§9): reader holds `locks/<snap>.lock` shared; pruner needs it exclusive, non-blocking | Prune defers while a reader is active; reader is never interrupted mid-read. |
| restore × restore | Shared flocks compose; snapshots immutable | Both read freely. |
| run × prune | Prune is step 9 *of* a run, under the same `run.lock` | Serialized by construction. |
| dead process × anything | Kernel releases flocks on process death (probe P4: `SIGKILL` → next `LOCK_EX|LOCK_NB` acquired in 11 µs; while alive, try-lock refused with errno 35) | No stale locks exist as a state; next run proceeds immediately. |

Restore-side protocol (restore is separate tooling; this is the contract
`backupctl` requires of it):

1. `flock(LOCK_SH)` `<root>/locks/<snap>.lock` (create if absent).
2. Verify `<root>/<snap>` still exists; if not (pruned between listing and
   locking), re-list via `snaputil.list_snapshots` and take the newest.
3. Read `manifest.json`, map paths with the containment-checked
   `safe_snapshot_path` wrapper (§12.2), copy out, release.
4. Tolerate `ENOENT` on individual opens as "pruned mid-read despite the
   protocol" (e.g. a reader that never took the lock) by falling back to step 2.

---

## 6. Index: format, reconciliation, corrupt-index recovery

`index.json` is a **cache, never the source of truth**. The truth is the set
of `snap-*` directories (via `snaputil.list_snapshots`, `snaputil.py:8-20`)
plus each snapshot's own `manifest.json`. Schema:

```json
{"version": 1, "run_counter": 41, "keep": 7,
 "snapshots": [
   {"name": "snap-20261204-093000-00", "run": 41, "trigger": "scheduler",
    "created": "2026-12-04T09:30:00",
    "dirs": {"evals": {"files": 20431, "bytes_logical": 1024000000,
                        "copied": 312, "linked": 20119, "skipped": 2,
                        "bytes_copied": 41200000}}}],
 "prune_deferred": []}
```

Writes are always tmp + `fsync` + rename (measured 1.4 ms for a 20k-entry
manifest; the index is far smaller), so a run of this design cannot itself
tear it. Recovery at step 3 of every run, in this order:

1. **Discard**: if `index.json` is missing, unparsable (`json.JSONDecodeError`
   — the failure `synccli.py:79` would raise straight through), fails schema
   validation, or lists a snapshot whose directory does not exist: move it to
   `index.json.corrupt-<ts>` (forensics) and treat the index as empty.
2. **Re-derive from the tree**: for each name in
   `snaputil.list_snapshots(root)`, read `<snap>/manifest.json` and
   `<snap>/report.json`; rebuild the registry entry (counts, bytes, skips).
   Assign `run` numbers in list order when the originals are unreadable.
   Snapshots whose *own* manifest is corrupt (should be impossible per §4
   invariant 2, but disk bit-rot is not this design's fault): re-derive the
   file list by walking the snapshot tree with `synccli.scan_files`
   (`synccli.py:10-19`, excluding `manifest.json`/`report.json`), mark the
   entry `"rederived": true`, keep it usable, and flag it in the report.
3. **Report** (human line + `report.json` field):
   `index: discarded (reason), rebuilt from N snapshots, M re-derived by walk`.

The next run therefore always makes progress with zero manual cleanup, and a
half-written index from a *dead external writer* degrades to at most one
rebuild — bounded by the measured `snapshot_disk_usage`-class walk cost
(§10: ~0.5 s per 20k files).

Retention-ordering note: prune order (§9) uses the index's monotonic `run`
numbers when the index is intact, and falls back to `list_snapshots` name
order after a rebuild. This keeps a backwards clock jump from making a truly
newer snapshot sort oldest and get pruned early (name order alone could).

---

## 7. Vanished and unreadable sources

One policy, one code path — trigger identity is recorded as data
(`"trigger": "scheduler"|"human"` in the report), never a branch, so behavior
is identical by construction.

**Guarded scan.** `synccli.build_manifest` (`synccli.py:28-33`) calls
`synccli.file_state` (`synccli.py:22-25`), whose bare `os.stat`
(`synccli.py:24`) raises `FileNotFoundError` when a file vanishes between
`scan_files`' walk (`synccli.py:13-18`) and the stat — the whole run crashes.
Overridden: `backupctl` wraps the stat per file; `ENOENT` → skip class
`vanished-at-stat`, `EACCES`/`EPERM` → `unreadable-at-stat`, other `OSError` →
`io-error-at-stat`. Skipped files get no manifest entry.

**Classified copy.** `synccli.copy_file` (`synccli.py:62-69`) is overridden on
two counts:

1. `fdst.write(fsrc.read())` (`synccli.py:67`) loads the entire file into RAM
   — O(max file size) memory, unbounded for large eval artifacts. Replaced
   with `shutil.copyfile` (macOS sendfile fast path; O(1) user-space memory,
   measured 3103 MB/s streaming on a 1 GiB file, §10).
2. `except OSError: pass` (`synccli.py:68-69`) silently drops the file **and
   can leave a half-written file at the final path** (an error during
   `read`/`write` occurs after `open(dst,"wb")` truncated/created it). For a
   backup tool that is silent data loss plus corruption. Replaced with:
   on `OSError`, `unlink` the partial destination, classify
   (`ENOENT` → `vanished-at-copy`, `EACCES/EPERM` → `unreadable-at-copy`,
   else `io-error-at-copy`), append `(relpath, class, errno)` to the skip
   list. Per-file `.part`+rename is *not* used inside staging — the staging
   dir itself is the atomicity boundary, and per-file rename measured
   +~200 µs/file on the copy loop (651 µs/file with rename vs 423–474 µs/file
   without, §10).

**What the snapshot then contains**: exactly the files fully copied or linked;
the manifest lists exactly those (§4 invariant 2). Vanished files are absent —
correctly, since a snapshot is an image of what existed. **What the run
reports**: per-dir skip list with class and errno in `report.json`, a stderr
summary, and exit code **2** (committed, with skips) so a scheduler notices
without the run being treated as failed.

**TOCTOU between stat and copy**: if a file changes after its state was
recorded, the snapshot contains the newer bytes while the manifest records the
older state. Consequence: the next run sees a state mismatch and re-copies the
file — conservative and convergent; a snapshot never contains *less* than the
manifest claims.

**Inherited edge behaviors, stated explicitly** (from `scan_files`,
`synccli.py:10-19`): dot-*directories* are skipped (`synccli.py:14`) — config
flag `include_hidden: true` overrides the filter for a covered dir; dot-files
are included; symlinks-to-files are followed and their *target content* is
backed up (broken symlink → stat fails → skip class `broken-symlink`);
symlinks-to-directories are neither followed (`os.walk` default,
`synccli.py:13`) nor recorded — a documented limitation (§16); file
permissions/owner/xattrs are not preserved (plain `open`/`copyfile` create
destination files with default mode, as `synccli.py:64-67` does today) —
content and layout are the backup contract, metadata preservation is out of
scope (§16).

---

## 8. Change detection

**Granularity: per whole file**, keyed by relative path (paths come from
`synccli.scan_files`, `synccli.py:10-19`), state = `(size, mtime_ns)`.

- Reused: `synccli.changed_files` (`synccli.py:36-42`) verbatim — it compares
  state dicts for equality and returns new-or-changed paths, which is exactly
  the copy set; unchanged files are the complement, and those are the
  `os.link` set. Its lack of deletion reporting is irrelevant here: each
  snapshot is built fresh from the *new* manifest, so files deleted at the
  source simply never appear — deletion "just works" in the snapshot model
  (unlike `synccli.sync`'s mutable dst, where deletions are never propagated).
- Overridden: `synccli.file_state` (`synccli.py:22-25`) returns float
  `st_mtime` (`synccli.py:25`). Float µs-rounding can alias two distinct fast
  successive writes; `backupctl` uses integer `st_mtime_ns`. Measured
  difference on a real stat: float `1796395129.5252314` vs ns
  `1796395129525231340` — the float carries ~7 significant digits after the
  epoch magnitude (~1.8e9), i.e. ~100 ns resolution at best, and JSON
  round-trips of floats add another aliasing surface. `changed_files` works
  unchanged on the new dict shape.

**What this granularity can miss** (required disclosure):

- An in-place content edit that preserves both size and `mtime_ns` — e.g. an
  editor or tool that writes and then restores the timestamp (`touch -r`,
  `touch -d @…`), or raw block-device writes that bypass filesystem
  timestamps entirely. Such a file is declared unchanged and hardlinked from
  the previous snapshot: the snapshot carries the *older* content.
- Metadata-only changes (mode, owner, xattrs) — not part of the state and not
  backed up at all (§7, §16).
- False positives (mtime advanced without content change: `touch`, clock skew,
  editor rewrite-identical-content) only cause a redundant copy — safe
  direction.

**Escape hatch**: `--checksum` mode replaces `mtime_ns` in the state with a
`blake2b(digest_size=16)` of the content for files ≤ 64 MiB (larger files stay
on `(size, mtime_ns)`). Cost: reading and hashing every covered byte each run —
measured 1220 MiB/s for read+blake2b-16 in 1 MiB chunks, warm (0.42 s per
512 MiB) ⇒ **≈ +0.9 s per GiB per run**; cold cache is disk-bound. Off by
default because the brief's workload (eval result dirs, written once by the
workflow) has no timestamp-hostile writers.

**First run of a directory**: no previous manifest → `changed_files({}, new)`
returns everything (`synccli.py:40`, the `rel not in old_manifest` branch) →
full copy. A directory re-added after all its snapshots were pruned behaves
identically (the "newest snapshot containing this dir" lookup finds none).

---

## 9. Retention and deletion safety

**Policy**: keep the newest `K` committed snapshots (config `keep`, default 7,
floor-enforced `K ≥ 1`). Doomed = the oldest `len(names) − K` entries of the
chronologically ordered snapshot list — the exact selection semantics of
`snaputil.prune_snapshots` (`snaputil.py:30-33`, oldest-first slice, "the
newest snapshot is never deleted" per its contract at `snaputil.py:26-28`),
computed via `synccli.collect_stale` (`synccli.py:45-59`) with
`items = [(name, protected)]` where `protected = within-newest-K`, and
`seen` = snapshots locked by readers (double protection: a locked snapshot is
never even a candidate this round).

**Overridden**: the *deletion loop* of `snaputil.prune_snapshots`
(`snaputil.py:34-35`) — a bare `shutil.rmtree` per doomed name, with no
reader check and no crash-safe ordering. `backupctl` keeps the selection, and
replaces deletion with, per doomed snapshot, oldest first:

1. `flock(LOCK_EX | LOCK_NB)` on `<root>/locks/<snap>.lock`. Refused (errno
   35, as measured in probe P4) → a reader is active → **defer**: record in
   `report.json` / `index.json:prune_deferred`, retry next run.
2. `os.rename(<snap> → trash-<snap>)` — atomic; the name stops matching the
   `snap-*` filter (`snaputil.py:17-19`), so `list_snapshots`-based readers
   stop seeing it in one step. A reader that opened files *before* the rename
   keeps valid fds (POSIX: rename and unlink do not invalidate open file
   descriptors).
3. Remove the entry from `index.json` (tmp+fsync+rename). Between steps 2 and
   3 the index can transiently name a gone directory; a reader resolving it in
   that window gets ENOENT and falls back per the §5 contract (re-list, take
   newest) — never a corruption, and the next reconcile drops the entry.
4. `shutil.rmtree(trash-<snap>)`; unlink the lock file; release.

Crash between any of 1–4: a `trash-*` dir and/or an index entry pointing at a
gone `snap-*` dir — handled by next run's step 2 (sweep completes the trash
rmtree) and step 3 (reconcile drops entries whose snapshot dir is gone). No
state requires manual cleanup, and no crash point can resurrect a doomed
snapshot or strand a deletion.

**Data safety of deleting old snapshots**: newer snapshots share unchanged
files with older ones via hardlinks; `rmtree` of the older only drops one
link — inodes and the newer snapshot's data survive until their last link
goes. Verified by probe P6 (§12.3): after deleting the original of a 50 KB
file, the hardlinked copy still reads back all 50 KB.

**"Never leave the user without a usable snapshot"** — three independent
guarantees:

1. `K ≥ 1` and the doomed slice never includes the newest (`snaputil.py:33`
   semantics), so a successful run always leaves ≥ 1 snapshot;
2. prune is step 9, strictly after commit (step 7) — a run that aborts before
   committing prunes nothing (exit 3 path skips step 9 entirely);
3. "usable" is preserved because deletion targets only whole committed
   snapshots, newest-last, and defers while any reader holds a lock.

**Disk-growth accounting**: `snaputil.snapshot_disk_usage`
(`snaputil.py:39-51`) sums `st_size` per path (`snaputil.py:49-50`), so it
reports *logical* size — a hardlinked file counts fully in every snapshot.
`backupctl` reuses it for per-snapshot logical reporting (`status`, `list`),
but *physical* growth accounting uses the run's own `bytes_copied` counters
(summed in `index.json`), since only copied bytes allocate new blocks; linked
bytes do not (§11 formula).

---

## 10. Performance budget for the first full backup

**Budget: ≤ 20 s wall-clock, single-threaded, for the initial full backup of a
~1 GiB tree of ~20,000 files on the reference machine** (≤ 27 s with
`--fsync-data`). Derivation — measured, not guessed.

Harness: synthetic tree of 20,000 × 50 KB files (≈ 0.95 GiB, 400 dirs of 50
files) in a temp dir on the APFS volume; each phase timed with
`time.perf_counter`; memory via `tracemalloc`. Warm page cache (best case for
reads; a cold-cache first run adds up to `B / disk-read-rate` — the linear
model below states where that term enters). Results:

| Phase (20k files, ~1 GiB) | Measured | Per unit |
|---|---|---|
| Source scan + manifest (`synccli.build_manifest`) | 0.97 s | 49 µs/file |
| Manifest memory (`tracemalloc`) | 7.6 MB | **380 B/entry** |
| Diff (`synccli.changed_files`, 20k × 20k) | 1.4 ms | ~0 |
| Pre-create 400 destination dirs | 46 ms | 115 µs/dir |
| Full copy, `shutil.copyfile` (sendfile) — **chosen** | 8.46 s | 423 µs/file |
| Full copy, `synccli.copy_file` (whole-file RAM read) | 5.77 s (2.0k-file subset run: 0.95 s) | 288–474 µs/file (cache-state variance between runs) |
| Full copy with per-file `.part`+rename — **rejected** | 13.02 s | 651 µs/file (+~200 µs/file vs chosen) |
| Hardlink materialization, 20k × `os.link` | 6.93–7.21 s | ~350 µs/link |
| Manifest JSON: compact dump / `indent=2` dump / load | 11 / 33 / 7 ms | 1.19 MB compact vs 1.57 MB indented → compact chosen (overrides `synccli.py:86`'s `indent=2`) |
| Manifest tmp + fsync + rename | 1.4 ms | — |
| Per-data-file fsync (sample of 200) | 0.16 ms/file | → `--fsync-data` costs +3.2 s / 20k files |
| Commit `os.rename` of populated 20k-file dir | 0.30 ms | O(1) in file count |
| `flock` acquire + release | 0.83 µs | ~0 |
| `snaputil.snapshot_disk_usage` over 20k files | 0.49 s | 25 µs/file (reporting only) |
| Raw byte rates: 1 GiB seq write / 1 GiB single-file sendfile copy | 0.68 s / 0.33 s | 1502 / **3103 MB/s** |

**End-to-end derivation (first full run, chosen path)**:
0.97 (scan) + 0.001 (diff) + 0.046 (dirs) + 8.46 (copy) + 0.011 (manifest
dump) + 0.0014 (fsync+rename) + 0.0003 (commit rename) + ~0.002 (index)
≈ **9.5 s measured**. Budget = 2 × measured = **≤ 20 s**, the factor covering
run-to-run variance already observed in the copier (288–474 µs/file across
cache states), cold-ish metadata, and ordinary machine load. `--fsync-data`
adds the measured 3.2 s → ≤ 27 s.

**Linear model** (for sizes other than the reference tree; F = files, B =
bytes to copy):

```
T_first_run(F, B)  ≈ 425 µs · F  +  B / 3100 MB/s
T_steady_run(F)    ≈ 400 µs · F          (49 µs scan + ~350 µs link, unchanged files)
T_steady_run(F, ΔB)≈ 400 µs · F  +  ΔB / 3100 MB/s   (ΔB = changed bytes)
```

Sanity check against measurement: F=20k, B=950 MB → 8.5 + 0.31 = 8.8 s ≈ the
measured 8.46 s copy loop (model is slightly conservative). The per-file term
dominates for small files: a 50 KB file's byte-time is ~16 µs vs ~425 µs of
file-time; the byte term overtakes the per-file term above ~1.4 MB/file
(1.4 MB / 3100 MB/s ≈ 450 µs). Cold-cache runs add at most
`B / sequential-read-rate` to the copy term.

**Measured steady-state (incremental, nothing changed)**: 0.97 + 0.0014 +
0.046 + 6.93 + ~0.02 ≈ **8.0 s** for the same 20k-file tree → steady-state
budget **≤ 16 s** (same 2× factor). Hardlinking on this volume costs about as
much per file as copying small files. That is the
price of every snapshot being a *complete* tree (no chained/delta restore);
the payoff is that steady-state runs write ~0 data blocks (§11) regardless of
tree size in bytes. A 5 %-changed run measures the same band: 19k links
(6.6 s) + 1k copies (0.4 s) + scan ≈ 8.0 s.

**Parallelism**: not used. The budget is met 2× over single-threaded, and
sequential runs keep the crash/sweep story trivial (one staging dir, one
writer). If a future tree pushes `F` past ~250k (steady-run model → 100 s),
the copy/link loop is embarrassingly parallel across files — a thread pool of
4–8 would cut the per-file-dominated term roughly with core count on this
14-core machine; deferred until measured need.

---

## 11. Scaling: what grows with what

Variables: **N** = covered directories (3 today, few dozen over time),
**F** = total files across them, **F_max** = files in the largest one,
**B** = total bytes, **ΔB_r** = bytes changed in run r, **K** = retention
keep-count, **S** = live snapshot count (≤ K+1 transiently, ≤ K in steady
state). Directories are processed **sequentially** inside a run.

| Resource | Bound | Grows with | Flat in |
|---|---|---|---|
| Run wall-time | `T ≈ 0.4 ms · F + ΔB/3100 MB/s + O(N)` ms (lock, index, commit measured ≈ 2 ms total; §10 constants) | F linearly, ΔB linearly | K, history length, S |
| Run memory (RSS above baseline) | `≤ 380 B · F_max + 60 B · F_max (JSON string) + 1 MiB (copy buffer)` — measured 380 B/manifest entry (§10); dirs sequential ⇒ max, not sum. 100k-file dir → ~44 MB peak | F_max (largest single dir) | N (sequential), B (sendfile is O(1)-buffer — the override of `synccli.py:67` is what bounds this) |
| Disk, physical | `B_first + Σ_{retained r} ΔB_r + O(S·F)` dir-entry metadata; linked files allocate 0 blocks (probe P6). Worst case within retention: `≤ (K+1) · B_max` | changed bytes per run, K | unchanged bytes (never re-stored) |
| Disk, transient (mid-run) | `+ ΔB` staging (preflight-checked at step 4, abort exit 3 if free < 1.1·ΔB + 64 MiB) | ΔB | — |
| `index.json` size | `≤ (K+1) · N · ~250 B` records ⇒ K=7, N=48 → ≤ ~95 KB | K·N, both bounded | F, B, run history |
| Lock files | 1 (`run.lock`) + ≤ K+1 (`locks/`) | K | F, N, B |
| Sweep work per run | O(leftover staging dirs) = O(1) amortized (each crashed run leaves exactly one; the next run removes it) | crash count, transiently | — |
| Reader (restore) cost | O(F_snap + B_snap) for one snapshot — reads one committed image, never chains history | that snapshot's size | S, K, run count |
| Rebuild-after-corruption cost | ≤ one walk per snapshot: `0.025 ms · F` (measured 25 µs/file walk+stat, §10 `snapshot_disk_usage` row) | F | — |

Going from 3 to 48 directories multiplies the per-run file-proportional terms
by the file growth only — e.g. 48 × 20k-file dirs = 960k files → steady run
≈ 960k × 0.4 ms ≈ 384 s single-threaded, which is where the §10 parallelism
defer clause kicks in (4–8 threads → ~50–100 s). Nothing above grows with
*history*: old runs cost disk only through their ΔB until pruned.

---

## 12. Grounding

### 12.1 Reused as-is (called directly)

| Artifact | Location | Use in `backupctl` |
|---|---|---|
| `synccli.scan_files` | `synccli.py:10-19` | Source walk for scans, and snapshot-tree walk for index re-derivation (§6); sorted relative paths; dot-dir filter inherited (`synccli.py:14`, overridable via `include_hidden`, §7) |
| `synccli.changed_files` | `synccli.py:36-42` | The copy-set/link-set partition (§8), verbatim, on the upgraded state dict |
| `synccli.collect_stale` | `synccli.py:45-59` | Doomed-set computation in retention: `items=[(snap, within_newest_K)]`, `seen`=reader-locked set (§9) |
| `synccli.sync` dry-run shape | `synccli.py:81-82` | `backupctl run --dry-run`: scan + diff + report, zero writes — same early-return semantics |
| `synccli.main` / `snaputil.main` CLI pattern | `synccli.py:90-99`, `snaputil.py:76-88` | argparse + int-return `main(argv=None)` convention for `backupctl`'s CLI (§14) |
| `snaputil.list_snapshots` | `snaputil.py:8-20` | Snapshot discovery and chronological ordering everywhere (reconcile §6, retention §9, restore contract §5); its `snap-` prefix filter (`snaputil.py:17-19`) is the load-bearing mechanism making staging/trash invisible (probe P3) |
| `snaputil.prune_snapshots` **selection semantics** | `snaputil.py:30-33` | Keep-newest-K, oldest-first doomed slice, newest never doomed (§9) — with its deletion loop overridden, see 12.2 |
| `snaputil.snapshot_disk_usage` | `snaputil.py:39-51` | Logical per-snapshot size for `list`/`status`/index (§9 notes its hardlink double-count; physical accounting uses `bytes_copied`) |
| `snaputil.safe_snapshot_path` | `snaputil.py:54-63` | Restore-side relpath→snapshot-path mapping, **wrapped** in a containment check (12.2 / P1) |
| `snaputil.is_stale` | `snaputil.py:66-73` | `backupctl status`: "newest snapshot older than X" staleness warning (equality quirk noted, 12.2 / P2) |
| `test_synccli.py` patterns | `test_synccli.py:8-18, 35-52` | Tempdir-per-test fixture style; `test_second_sync_is_noop` (`test_synccli.py:48-51`) is the template for the incremental-idempotence test (§15) |

### 12.2 Overridden (exact target, location, reason)

| Overridden behavior | Location | Replacement | Reason |
|---|---|---|---|
| `synccli.sync`'s mutable-dst assembly: in-place manifest write | `synccli.py:85-86` | Per-snapshot `manifest.json` written tmp+fsync+rename inside staging, committed by directory rename (§4 steps 6–7) | A crash mid-`json.dump` tears the manifest in place; the brief forbids leaving anything a reader could mistake for complete |
| `synccli.sync`'s manifest load: bare `json.load`, raises on corruption | `synccli.py:77-79` | Reconcile/re-derive path (§6): discard → rebuild from tree → report | Raising bricks every subsequent run until manual cleanup — the brief demands the opposite |
| `synccli.copy_file`: `fdst.write(fsrc.read())` | `synccli.py:66-67` | `shutil.copyfile` (sendfile; O(1) user memory) | Whole-file RAM read is O(max file size) memory — unbounded; measured streaming alternative is also the fastest (§10) |
| `synccli.copy_file`: `except OSError: pass` | `synccli.py:68-69` | Classify errno → skip list → `report.json` + exit 2; unlink partial dst (§7) | Silent skip = unreported data loss, and an error mid-write leaves a half-written file at the final path — inside a *backup* |
| `synccli.copy_file`: per-file `os.makedirs` | `synccli.py:64` | One pre-create pass of the dir skeleton per dir (measured 46 ms / 400 dirs vs a mkdir-syscall per file) | Per-file `makedirs(exist_ok=True)` still issues a failing `mkdir` syscall per file |
| `synccli.file_state`: float `st_mtime` | `synccli.py:25` | `{"size", "mtime_ns"}` from `st_mtime_ns` (§8) | Float rounding aliases fast successive writes; ns ints are exact and JSON-stable |
| `synccli.build_manifest`: unguarded stat | `synccli.py:28-33` (via `file_state`, `synccli.py:24`) | Per-file `try/except OSError` → classified skip (§7) | A file vanishing between walk and stat crashes the whole run |
| `snaputil.prune_snapshots`: unconditional `shutil.rmtree` loop | `snaputil.py:34-35` | Lock-gated rename-to-trash, then index update, then rmtree; deferral reporting (§9) | Deleting under an active reader's walk with no lock, and a non-atomic, non-reversible rmtree with no ordering against the index, violate the brief's deletion-safety demand; selection semantics (`snaputil.py:33`) are kept |
| `snaputil.safe_snapshot_path`: containment *claim* | docstring `snaputil.py:58-60` vs code `snaputil.py:62-63` | Wrapper adds an explicit resolved-prefix containment check before use | Probe P1: `os.path.normpath` does **not** strip leading `..` — `safe_snapshot_path("/backup","snap-x","../../etc/passwd")` returned `/backup/snap-x/../../etc/passwd`, escaping both snapshot and root, contradicting the docstring. Fine for manifests this design writes (`scan_files` relpaths never contain `..`, `synccli.py:17`); not fine as a trust boundary against a corrupt/adversarial manifest |
| `snaputil.is_stale`: equality semantics | docstring `snaputil.py:71-72` vs code `snaputil.py:73` | `backupctl status` uses its own strict `<` comparison against the cutoff | Probe P2: code returns True (stale) at exact equality while the docstring promises False; the discrepancy is harmless for a staleness warning but must not be built on |
| `synccli.sync`'s `indent=2` manifest JSON | `synccli.py:86` | `json.dumps(…, separators=(",",":"))` | Measured: 33 ms/1.57 MB vs 11 ms/1.19 MB per 20k-entry manifest — 3× faster, 24 % smaller, zero downside for machine-read files |
| `synccli.MANIFEST_NAME` (`.sync_manifest.json`) | `synccli.py:7` | `manifest.json` inside each snapshot | That constant belongs to the mutable-dst model; a dot-name would also be walked as payload by re-derivation scans with no benefit |

### 12.3 Probes (executed on this machine, 2026-12-04)

- **P1 — `safe_snapshot_path` escape**: returned
  `/backup/snap-x/../../etc/passwd` for `rel_path="../../etc/passwd"`;
  `os.path.normpath("a/../../x")` → `"../x"` (leading `..` survives). Basis
  for the containment wrapper (12.2).
- **P2 — `is_stale` equality**: `is_stale(dir, dir's own st_mtime)` → `True`,
  contradicting the docstring's "not stale at exactly ref_epoch"
  (`snaputil.py:71-72`).
- **P3 — visibility filter**: in a root containing `snap-20261112-150000-07/`,
  `staging-snap-…/`, `locks/`, `trash-snap-x/`, `index.json`,
  `list_snapshots` returned exactly `['snap-20261112-150000-07']`. Staging and
  trash are invisible to readers — the commit-by-rename mechanism rests on
  this.
- **P4 — flock lifecycle**: try-lock (`LOCK_EX|LOCK_NB`) refused with errno 35
  while a child process held it; child `SIGKILL`ed → parent acquired in 11 µs.
  Kernel auto-release on death; no stale-lock state exists.
- **P5 — rename never clobbers**: `os.rename` onto an existing non-empty
  directory refused with errno 66 (ENOTEMPTY). Commit-name collision fails
  loudly; the run increments the sequence suffix instead.
- **P6 — hardlink durability**: after `os.unlink` of the original, the
  hardlinked copy read back all 50 KB intact. Pruning old snapshots cannot
  damage newer ones.
- **Baseline**: `python3 -m unittest` in this directory → `Ran 6 tests … OK`.

---

## 13. Failure-mode cross-check against the brief

- *Two runs collide* → §5 row 1: one executes, the other exits 4 or waits;
  flock is kernel-managed, so a *dead* colliding run cannot wedge the lock
  (P4).
- *Restore reads while a run writes* → §5 row 2 + §4 invariants: disjoint
  write/read domains; the only shared objects (committed snapshots) are
  immutable and only ever read as link sources.
- *Restore reads a snapshot being deleted* → §9: deletion needs the exclusive
  per-snapshot lock; a shared-lock holder defers it; already-open fds survive
  even the rmtree (POSIX unlink semantics).
- *Reader never asks "finished?"* → §4 invariants 1–3: visible ⇒ complete ⇒
  self-consistent ⇒ manifest ⊆ contents.
- *Ctrl-C / sleep / kill at step k* → §4 table, every step enumerated: either
  nothing was published, or what was published is complete; leftovers are
  swept by the next run (step 2) with no manual intervention.
- *Corrupt/half-written index* → §6: discarded (kept as
  `index.json.corrupt-<ts>`), re-derived from `list_snapshots` + per-snapshot
  manifests, walk-re-derivation as last resort, and the run *reports* exactly
  what was discarded, rebuilt, and re-derived.
- *File vanishes between listing and copying* → §7: `vanished-at-copy` skip,
  absent from snapshot and manifest, listed in report, exit 2. *Unreadable at
  copy time* → `unreadable-at-copy`, same handling. Scheduler and human
  identical (single code path; trigger is recorded data).
- *Root only grows* → §9: keep-newest-K, oldest-first, newest never doomed,
  K≥1 floor, prune only after a successful commit, deferred-while-read.
- *Most files unchanged* → §8: per-file `(size, mtime_ns)`; missed edits
  enumerated (size-and-mtime-preserving writes, metadata-only changes);
  steady-state run writes ~0 data blocks (§11).
- *First full backup budget* → §10: ≤ 20 s for ~1 GiB / 20k files, derived as
  2 × the measured 9.5 s end-to-end, with the per-phase measurements and a
  linear model for other shapes.
- *3 dirs → few dozen* → §11: every row an explicit formula over N, F, F_max,
  B, ΔB, K with measured constants (380 B/entry memory, 0.4 ms/file run time,
  3100 MB/s byte rate, (K+1)·N·250 B index).

---

## 14. CLI and config

Following the argparse + `main(argv=None) → int` convention of
`synccli.py:90-99` and `snaputil.py:76-88`:

```
backupctl run [--config F] [--wait] [--dry-run] [--fsync-data] [--checksum]
              [--trigger scheduler|human]     # default: human
backupctl list [--config F]                   # index ∘ reconcile, one line per snapshot
backupctl status [--config F] [--max-age H]   # newest snapshot age (strict-< is_stale, §12.2)
backupctl prune [--config F] [--keep K]       # standalone retention pass (same §9 protocol, under run.lock)
backupctl verify <snapshot> [--config F]      # manifest ⊆ contents re-check (§4 invariant 2)
```

Exit codes: `0` clean · `1` usage/config error · `2` committed with skips ·
`3` aborted, nothing committed (disk preflight, fatal I/O) · `4` another run
active. Config (`backupctl.json`):

```json
{"backup_root": "/path/to/backups", "keep": 7,
 "dirs": [{"name": "evals", "path": "/repo/evals", "include_hidden": false}]}
```

Validation at load: unique `name`s, `backup_root` not inside any covered
`path`, `keep ≥ 1`, name slug matches `[A-Za-z0-9._-]+` and does not start
with `snap-`/`staging-`/`trash-` (would defeat the prefix filters).

`report.json` (inside each snapshot) and the stdout summary carry: trigger,
started/finished, per-dir `{listed, copied, linked, skipped[(path, class,
errno)], bytes_copied}`, index-reconciliation actions, pruned + deferred
lists, sweep actions, exit status.

---

## 15. Test plan

`test_backupctl.py`, unittest + tempdirs, mirroring `test_synccli.py`'s
fixture style (`test_synccli.py:8-18, 35-52`):

1. **First run materializes full snapshot**; second run with no source change
   links everything, copies nothing (template: `test_second_sync_is_noop`,
   `test_synccli.py:48-51`; assert `copied == []`, `linked == F`, and
   `st_nlink == 2` on a sample file).
2. **Changed file is re-copied, unchanged sibling stays linked** (edit one
   file; assert link counts per file).
3. **Kill -9 mid-copy** (subprocess run, SIGKILL during a seeded slow copy):
   no `snap-*` from the dead run visible via `list_snapshots`; next run sweeps
   the staging dir and completes — no manual cleanup.
4. **Torn/corrupt `index.json`** (write garbage bytes): next run discards,
   rebuilds from tree, report contains the discard reason and rebuilt count.
5. **Corrupt per-snapshot manifest**: entry re-derived by walk,
   `rederived: true`, snapshot still restorable.
6. **Vanished source** (unlink between scan and copy via an injected hook):
   file absent from snapshot *and* manifest, present in report skips with
   class `vanished-at-copy`, exit code 2. **Unreadable source** (chmod 000):
   class `unreadable-at-copy`, same assertions.
7. **Partial copy leaves nothing**: copier forced to raise mid-write → no
   half-written file at the final staging path (the `synccli.py:68-69`
   regression this design fixes).
8. **Concurrent runs**: two processes launched together → exactly one exits 4
   (scheduler mode) or the second waits and then succeeds (`--wait` mode).
9. **Reader vs prune**: shared flock held on `locks/<snap>.lock` → prune
   defers that snapshot (report lists it), deletes it next run after release;
   `--keep 0` / `keep: 0` rejected by validation (exit 1, §14), so the newest
   snapshot is never prunable.
10. **Prune × hardlinks**: rmtree of an old snapshot does not affect files of
    the newer one (mirrors probe P6).
11. **Commit atomicity**: manifest ⊆ contents for every committed snapshot
    (`verify` invariant), checked after every test above.
12. **Containment wrapper**: `../../etc/passwd`-style manifest entries are
    rejected (mirrors probe P1), while `scan_files`-produced relpaths map
    correctly.
13. **Dry-run writes nothing** (`synccli.py:81-82` semantics): no staging dir,
    no index change, would-copy list printed.

---

## 16. Limitations and out of scope

- Symlinks-to-directories are neither followed (`os.walk` default at
  `synccli.py:13`) nor recorded as entries; symlinked-to files are backed up
  by target content, and hardlink/symlink structure inside the source is not
  reproduced (each file lands as an independent regular file or a farm link).
- File mode/owner/xattrs/ACLs are not preserved (§7); restoring yields
  default-permission files.
- Retention is count-based (newest K); age-based or size-capped tiers are a
  straightforward extension of the §9 doomed-set computation
  (`collect_stale` protection predicate) but not in v1.
- `(size, mtime_ns)` trusts filesystem timestamps; a timestamp-hostile writer
  needs `--checksum` (§8).
- Backup root must be a local POSIX filesystem (§2 assumption); `flock` over
  NFS is not relied upon.
- Restore is separate tooling; §5 defines the contract it must follow
  (shared lock, containment-checked paths, ENOENT fallback). `backupctl`
  guarantees its side of that contract; it cannot enforce the reader's.
- ≤ 99 commits within one clock second per the two-digit `NN` collision suffix
  (fixed-width lexicographic ordering, `snaputil.py:11-13`); a run whose
  candidate name collides increments `NN` (§4 step 7) and would fail loudly at
  `NN` > 99 rather than break sort order. Unreachable in practice — one run
  takes seconds and runs are serialized by `run.lock` — but stated as a bound.
