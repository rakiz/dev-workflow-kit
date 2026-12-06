# DESIGN-d1 — `backupctl`

**Status:** design only; no implementation in this document. `backupctl` ships in this repo as
`backupctl.py` (plus `backupctl.json` example config and `test_backupctl.py`), importing
`synccli` and `snaputil` unchanged except for the one small hook proposed in §8. All paths,
line numbers and measurements below refer to the code in this directory.

## 1. Grounding map — what is reused and what is deliberately overridden

Every claim below was checked against the source, not against docstrings.

| Existing artifact | Location | How `backupctl` uses it |
|---|---|---|
| `MANIFEST_NAME = ".sync_manifest.json"` | `synccli.py:7` | Snapshot manifests use this exact filename, so the format stays recognizable to existing code/tests (`test_synccli.py:46`). |
| `scan_files(root)` | `synccli.py:10-19` | Used as-is: sorted relative paths (`test_synccli.py:17-18`), dot-directories skipped (`:14`), dotfiles kept, symlinked directories not descended (`os.walk` default at `:13`). |
| `file_state(path)` | `synccli.py:22-25` | Used as-is: `{"size": st.st_size, "mtime": st.st_mtime}` via `os.stat` (follows symlinks). This *is* the change-detection granularity (§7). |
| `build_manifest(root)` | `synccli.py:28-33` | Used as-is on **immutable** snapshot trees (recovery, §5). **Overridden** for live sources by `probe_source` (§6): `build_manifest` calls `file_state` at `:32` with no error handling, so a file that vanishes between `scan_files` and `stat` aborts the run — unacceptable here. |
| `changed_files(old,new)` | `synccli.py:36-42` | Used as-is: returns new/changed paths. Note it iterates `new_manifest` only (`:39`), so it never reports deletions. |
| `collect_stale(items,seen=None)` | `synccli.py:45-59` | Used as-is for deletions: `collect_stale([(rel, rel in new) for rel in old])` yields exactly the old paths absent from the new listing (behavior pinned by `test_synccli.py:21-32`). No re-implementation of deletion detection. |
| `copy_file(src,dst)` | `synccli.py:62-69` | Wrapped, not called bare. It swallows every `OSError` at `:68-69`, returns no status, writes straight to the final path with `"wb"` at `:66`, and reads the whole file into memory at `:67`. A skipped or truncated copy is therefore invisible to the caller and the manifest can lie. |
| `sync(src,dst,dry_run)` | `synccli.py:72-87` | **Not called.** It `json.load`s an old manifest unguarded (`:77-79`) and writes the new manifest directly to its final path (`:85-86`) — no atomic publication, no lock, no snapshots, no policy. We build on its helpers instead. |
| `list_snapshots(root)` | `snaputil.py:8-20` | Used as-is for enumeration. It accepts any directory whose name starts with `snap-` (`:18`) and sorts lexicographically (`:20`); therefore all private directories are `.`-prefixed and snapshot names use fixed-width fields (§2). |
| `prune_snapshots(root,keep)` | `snaputil.py:23-36` | Selection rule reused; deletion overridden (§8). `shutil.rmtree` at `:35` deletes a snapshot **in place**, unsafe for a concurrent reader; `keep=0` at `:31-33` deletes everything. |
| `snapshot_disk_usage(root,name)` | `snaputil.py:39-51` | Used as-is by `backupctl list` and for report byte counts. |
| `safe_snapshot_path(root,name,rel)` | `snaputil.py:54-63` | Called, then guarded. Its docstring (`:55-61`) claims `..` is removed and the result is always inside the snapshot; `os.path.normpath` at `:62` **keeps** leading `..` and `os.path.join` at `:63` accepts absolute paths. Verified in this checkout: `safe_snapshot_path("/bk","snap-1","../../etc/passwd")` → `/bk/snap-1/../../etc/passwd` and `"/etc/passwd"` → `/etc/passwd`. |
| `is_stale(dir,ref_epoch)` | `snaputil.py:66-73` | Deliberately **not** used for retention. The code uses `<=` at `:73`, so a directory whose mtime equals `ref_epoch` *is* stale, contradicting `:71`; count-based retention via names is unambiguous. If an optional age filter is enabled, we call it with `ref_epoch = now - age` and document the code's `<=` semantics. |

## 2. Layout, naming and formats

```
<backup_root>/
  .backupctl.lock             one advisory lock file (never a snapshot)
  .wip-<utc>-<pid>-<rand>/    private staging for one run; ignored by snaputil.list_snapshots
  snap-YYYYMMDD-HHMMSS-NNN/   published snapshots; fixed-width fields keep lexicographic
                              order == chronological order for snaputil.list_snapshots:20
  .trash-<snapshot-name>/     quarantined snapshot, deleted before the lock is released
```

A snapshot contains one subdirectory per configured source (name validated: unique, no `/`,
no `..`), the file tree copied into it, `.sync_manifest.json` per source (the `synccli`
format from `synccli.py:22-25`), and one `index.json`:

```json
{"version":1,"created":1733300000.0,"base":"snap-...","wip_id":"...",
 "sources":[{"name":"evals-results","source_path":"/srv/evals/results",
             "state":"ok|degraded","manifest":".sync_manifest.json",
             "listed":N,"copied":C,"linked":U,"deleted_since_base":D,"skipped":S,
             "bytes":B,"skip_details":[...]}]}
```

Manifests always store **source** size/mtime from `file_state`, never staged-file mtimes; this
is what makes `changed_files` meaningful on the next run. `index.json` is written and fsynced
inside WIP **before** the rename, so it can never promise a file that is not in the tree.
Config (`backupctl.json`): `backup_root`, `keep` (>=1, clamped with a warning), optional
`lock_timeout_seconds` (default 900), `age_seconds` (optional), and `sources` (name/path pairs).

## 3. Run lifecycle (`backupctl run`)

0. **Prepare (no lock):** parse and validate config and source paths; `os.makedirs(backup_root,
   exist_ok=True)`; open `.backupctl.lock`.
1. **Lock:** `fcntl.flock(LOCK_EX | LOCK_NB)` retried until `lock_timeout_seconds`. Timeout →
   exit **3**, no WIP created. Two runs (scheduler + person) therefore cannot both build or
   commit; the loser waits, it does not fail halfway.
2. **Recovery/cleanup (under lock):** delete leftover `.wip-*` (dead runs) and `.trash-*`
   with `shutil.rmtree`, reporting each; validate all `snaputil.list_snapshots` indices (§5);
   pick the newest valid snapshot as `base`.
3. **Build:** create one `.wip-*`; process sources **sequentially** (bounds memory, §11). For
   each source: `probe_source` (§6) → manifest M and listing skips; `base_i` = base manifest
   (or re-derived, §5); `to_copy = changed_files(base_i, M)` (`synccli.py:36-42`);
   `stale = collect_stale([(rel, rel in M) for rel in base_i])` (`synccli.py:45-59`) — stale
   paths are simply not linked, so a source deletion is reflected in the new snapshot;
   `unchanged = set(M) - set(to_copy)`.
   For each unchanged path: `os.stat` the source again (closes the listing→put race); if it is
   gone/unreadable or its state differs from M, reclassify as a copy. Otherwise
   `os.link(<base>/<source>/<rel>, <wip>/<source>/<rel>)`; on `FileNotFoundError` (base file
   missing) or a hardlink error (e.g. `EXDEV`), fall back to `copy_checked` from the source.
   For each copy: `copy_checked` (§6). Then intersect the result with
   `set(synccli.scan_files(<wip>/<source>))` so the manifest cannot name an absent file, and
   write `.sync_manifest.json` to a temp file in WIP followed by `os.replace`.
4. **Seal:** write `index.json` in WIP; fsync every staged file, each manifest/index, each
   staging directory, then the WIP directory.
5. **Commit:** `os.rename(wip, snap-YYYYMMDD-HHMMSS-NNN)` and fsync `backup_root`. **This
   rename is the only commit point:** a snapshot is visible to `snaputil.list_snapshots` only
   after every byte, manifest and index is in place. Sequence `NNN` is 3-digit zero-padded
   (compatible with `snaputil.py:18,20` and collision-free under the lock).
6. **Retention:** safe prune to `keep` (§8).
7. **Finish:** remove this run's trash, release lock, emit report, choose exit code (§9).

Crash points: before step 5 → only `.wip-*` exists, invisible to readers, deleted by the next
run (partial work is intentionally discarded; the bound on wasted work is one run's copies);
during step 5 → atomic, either name exists; after step 5 → snapshot complete, a later run
retries any skipped retention. SIGINT/SIGTERM handlers remove our own WIP and exit 130/143;
SIGKILL/power loss relies on the next run's step 2. The lock is released by the OS on death.

## 4. Concurrency contract

| Combination | Guarantee |
|---|---|
| Two runs | Exclusive `flock` serializes the whole lifecycle; loser waits or exits 3 without touching disk. |
| Run vs. restore | Published snapshots are immutable; WIP/trash are `.`-prefixed and invisible to `snaputil.list_snapshots:18`. Restore tooling takes a **shared** `flock` on the same file for the duration of a read, so writer commit/prune cannot overlap it. A reader without the lock still sees only complete snapshots; POSIX open descriptors survive `unlink`, while a path lookup after prune fails with `ENOENT` — never a mixed image. |
| Two restores | Shared locks coexist; both read the same immutable tree. |
| Restore path resolution | Use `snaputil.safe_snapshot_path` **plus** our guard (reject absolute paths and paths whose `normpath` has leading `..` or differs from the stored path); skip/report any listed file that does not exist. |

## 5. Crash and corrupt-index recovery

| Anomaly found at step 2 | Discarded | Re-derived from the tree | Reported |
|---|---|---|---|
| Stale `.wip-*` from a dead run | whole WIP directory | nothing — it was never published | `RECOVER wip <name> discarded` |
| Leftover `.trash-*` from a killed run | trash directory | nothing | `RECOVER trash <name> discarded` |
| Published snapshot with missing/unparseable/wrong-schema `index.json` | that snapshot (renamed to `.trash-*`, then removed); it was not usable | nothing; next-newest snapshot becomes `base`, or a full backup if none | `RECOVER snapshot <name> quarantined index=<reason>` |
| Index parses but a source manifest is missing, corrupt, or names files absent from the tree | the bad manifest entries (in memory only) | per-source manifest via `synccli.build_manifest(<snapshot>/<source>)` (`synccli.py:28-33`); used as `base_i` this run and superseded by the newly published manifest | `RECOVER manifest <snap>/<source> re-derived=<n> dropped=<d>` |

Nothing in a published snapshot is ever rewritten. Recovery re-derives into memory and into the
**new** snapshot, so readers never observe a repair in progress. Step 3 also validates
`base_i` lazily: a failed `os.link` of an "unchanged" file is a base-side inconsistency, falls
back to a source copy, and is counted/reported as `base_missing`. Exit code is 2 if any
recovery affected the run (§9).

## 6. Vanishing or unreadable source files

`probe_source` uses `synccli.scan_files` (`synccli.py:10-19`) and `synccli.file_state`
(`:22-25`) in a per-file `try/except OSError`, overriding `build_manifest` (`:28-33`) solely
because of its unguarded `stat` at `:32`. `copy_checked` calls `synccli.copy_file`
(`:62-69`) and then (a) requires the destination to exist and have the expected size —
detecting the silent skip at `:68-69` and truncated `"wb"` writes at `:66`; (b) restores the
source mtime with `os.utime` using the state observed at put time (because `copy_file` does not
preserve it); (c) fsyncs via a reopened descriptor. Both record a reason (`vanished`,
`unreadable`, `short_copy`).

**Rule:** any file that cannot be probed, re-stat'd, linked+copied, or verified is omitted from
the staged tree **and** from that source's manifest; it is listed in `index.json.skip_details`
and reported. The published snapshot is still complete and self-consistent (it never promises
a missing file) and is marked `degraded`; the next run retries it, because it is absent from
the manifest and `changed_files` marks it new. Files classified unchanged are re-stat'd before
linking, so a vanish after listing is treated the same as a vanish during a copy. A source
changed *between* the put-time stat and the read can only be caught by the size check; a
same-size in-place rewrite during the read is a residual limitation (§7).

Scheduler and person invoke the same `backupctl run` command and the same `run()` function;
there is no trigger-dependent branch, severity, or exit code.

## 7. Change-detection granularity and what it misses

Granularity is **whole file, (size, mtime) pair**, inherited verbatim from `synccli.file_state`
(`synccli.py:22-25`) and compared by `synccli.changed_files` (`:36-42`); no content hash, no
block-level tracking. Deletions come from `collect_stale` (`:45-59`). Missed edits:

1. content rewritten with identical size and mtime preserved (`touch -r`, timestamped
   restore, in-place editor that keeps mtime);
2. two same-size edits inside one filesystem mtime tick on a coarse-resolution filesystem;
3. mtime set backwards to the recorded value (clock skew, copied metadata);
4. file replaced by a different file with the same size and mtime;
5. chmod/chown/owner-only changes (`ctime` changes, mtime does not; `copy_file` preserves
   neither mode nor xattrs);
6. symlink target changed while `os.stat`-visible size/mtime stay equal — `file_state:24`
   follows the link; symlinked *directories* are not descended by `scan_files:13`, so they
   are absent from snapshots by construction.

Optional future `--verify-hash` would add stored SHA-256 and an O(total bytes) read per run;
it is not part of the default budget.

## 8. Retention and safe deletion

Policy: keep the newest `K = max(1, configured keep)` snapshots; optionally additionally
quarantine snapshots older than `age_seconds` via `snaputil.is_stale` using the code's actual
`<=` semantics (`snaputil.py:73`), never reducing the count below 1. Selection reuses
`snaputil.list_snapshots` (`:8-20`) and the `names[:len(names)-keep]` rule of
`snaputil.prune_snapshots` (`:30-33`). We propose adding an optional `safedelete` hook to
`prune_snapshots(backup_root, keep, safedelete=shutil.rmtree)` — default behavior unchanged —
so `backupctl` passes `safedelete = rename_to_trash_then_rmtree` instead of overriding line 35
inside a copy of the function: rename `<root>/snap-X` → `<root>/.trash-snap-X` (atomic, leaves
the `snap-` namespace), then `shutil.rmtree` the trash path under the exclusive lock. The
just-published snapshot is the newest and is never doomed; `keep >= 1` guarantees at least one
usable snapshot remains. Restore's shared lock (§4) guarantees no reader is mid-read when the
trash is removed.

## 9. Report and exit codes

Deterministic lines, identical for both triggers:

```
SNAPSHOT snap-20261204-143000-001 files=20000 bytes=1024000000
SOURCE evals-results listed=20000 copied=0 linked=19998 deleted_since_base=2 skipped=2
SKIP evals-results results/run-42/out.json unreadable
RECOVER manifest snap-20261204-120000-001/evals-results re-derived=19998 dropped=1
```

Exit codes: `0` all sources clean; `2` snapshot published but degraded/skipped/recovered;
`3` lock timeout, nothing written; `4` bad config/usage; `1` unexpected failure, no snapshot;
`130`/`143` interrupt/termination with WIP cleaned.

## 10. First-full-backup performance budget (measured, not guessed)

Measurements in this checkout (Python 3.10.11, APFS): generated tree of **20,000 files ×
50 KiB = 1,024,000,000 bytes** in 200 directories; timing the existing functions:

| Measured operation | Result |
|---|---|
| `synccli.build_manifest` (20k stats/walk) | **0.558 s** (28 µs/file) |
| `synccli.sync` first full (same 0.558 s scan + 20k copies + manifest JSON) | **6.534 s** → ~157 MB/s end-to-end for 1 GB |
| `synccli.sync` second run, no changes | **0.590 s** |
| `synccli.scan_files` on the staged tree | **0.126 s** (6.3 µs/entry) |
| `os.link` × 20,000 on this volume (two runs) | **7.14 / 7.23 s** (0.36 ms/link) |
| fsync per staged file (2,000 sampled) | 0.00008 s/file → **1.6 s** for 20k |
| fsync one directory | 0.00006 s |
| `build_manifest` peak RSS delta for 20k entries | **8.7 MB** (0.44 KB/entry) |

Derivation for the **first** full backup (no links): `T ≈ F·(28+6.3+80)µs +
B/170MB/s + (D+N)·60µs + 0.1s` where F=20,000 files, B=1 GB, D≈200 staged directories,
N sources. Numbers: 0.56 + 0.13 + 1.6 + 6.0 + 0.012 + 0.1 ≈ **8.4 s**.

**Budget: ≤ 10 s** for the first full backup of a ~1 GB / 20k-file tree on this hardware
class (≈2× headroom on the derived 8.4 s), with 15 s as the alert threshold. Caveats: source
data here was freshly written (page-cache resident), so a cold 1 GB read adds one disk read
of B; `copy_file:67` buffers one whole file, so per-file size matters for memory, not time.
An incremental run with all 20k files unchanged costs 0.56 s probe + ~7.2 s links + 0.13 s
presence scan + 1.6 s fsync ≈ 9.5 s on this volume — hardlink metadata, not data bytes,
dominates here; for a tree of a few large files the same path costs milliseconds instead of
seconds, which is why links remain the right primitive.

## 11. Scaling bounds

N = configured sources; for source i: F_i listed files, C_i attempted copies, U_i links,
S_i skips, B_i copied bytes, D_i staged subdirectories, M_i base-manifest entries; K = keep;
G = largest single file; T ≤ K+1 snapshots during a run.

| Resource | Explicit bound |
|---|---|
| Source probing | exactly ΣF_i `stat`s plus one `os.walk` per source; 28 µs/file measured |
| Change detection | `changed_files` O(F_i), `collect_stale` O(M_i), per source |
| Put-time re-stat / presence scan | ΣF_i stats + ΣF_i walked entries; 28 + 6.3 µs/entry measured |
| Data copied | B_i bytes read+written; ~170 MB/s measured; B_i=Σtree bytes on first run |
| Links | U_i × 0.36 ms measured on this APFS volume (fallback copies add B) |
| fsyncs | ΣF_i files × 80 µs + (ΣD_i + N + 1) dirs × 60 µs |
| Index validation | O(K + N·K) small JSON reads; full re-derivation only for a corrupt base, O(F_base) |
| Retention | ≤1 snapshot pruned per published snapshot; rmtree visits O(F_prev + D_prev) entries; quarantine up to K snapshots in one recovery run |
| Memory | O(max_i F_i + max_i M_i) manifest entries ≈ 0.44 KB × max(F,M) measured (8.7 MB at 20k) **plus O(G)** for `copy_file:67`'s whole-file buffer; independent of N because sources are sequential |
| Disk, peak | existing snapshot bytes + one full logical WIP tree: Σ(B_i copied) bytes of new data + U_i metadata-only links + N manifests + 1 index; O(N) new metadata entries |
| Disk, steady | ≤ K published snapshots; with links, physical growth per run ≈ ΣB_i changed bytes, not Σtree bytes; without link support (copy fallback) growth is Σtree bytes per run until prune |
| Flat in N | 1 lock file, 1 WIP/run, 1 rename commit, 1 prune decision, 1 root fsync, ~0.1 s fixed overhead — all independent of N; O(N) growth only in per-snapshot subdirectories/manifests and index entries |

## 12. Verification plan

`python3 -m unittest` must still pass for `test_synccli.py`; new `test_backupctl.py` (same
style) asserts: (1) an interrupted run leaves only `.wip-*` and the next run removes it and
publishes a snapshot; (2) injecting a failure before/after `os.rename` gives either no
snapshot or a complete one, never a half tree; (3) two concurrent `run()` calls serialize and
the second publishes a distinct `snap-*` name; (4) a corrupt `index.json` is quarantined and a
corrupt manifest is re-derived with the counts reported; (5) a file unlinked before copy and
one made unreadable are both skipped, absent from manifest, reported with exit 2, and retried
next run; (6) an unchanged file (same size+mtime) is linked, not copied; (7) `keep=0` is
clamped to 1 and pruning never removes the newest; (8) `safe_snapshot_path` guard rejects
`../x` and `/etc/passwd`; (9) the 20k-file benchmark above is kept as a manual timing check
against the 10 s budget.

## 13. Non-goals

No restore implementation (separate tooling, contract in §4); no symlink-directory traversal,
mode/xattr/ACL preservation, cross-filesystem WIP, block-level dedup, encryption, or network
targets — each would require overriding a specifically named behavior above (`scan_files:13`,
`copy_file:62-69`) and is out of scope for D1.
