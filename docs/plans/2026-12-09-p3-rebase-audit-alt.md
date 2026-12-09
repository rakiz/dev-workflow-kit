# P3 re-base audit #2 (alt lineage) — read-only analysis

Date: 2026-12-09 (~12:20–12:55 CET). Auditor: second independent auditor (different
lineage; auditor #1 worked in parallel from the same primary sources — their output was
NOT read, per the brief). Scope: re-base `docs/plans/workflow-v2.1.md` (plan v2.1) §3.3,
§3.5, §3.6, §4.1, §4.2, §8-P3 onto the post-0.10.0 tree, before anyone touches an agent
name. No file in either repo was renamed or edited by this audit; this document is the
only artifact written.

Proof convention follows the plan's (workflow-v2.1.md:16-19): every repo fact carries
`file:line` or the command that showed it; `[ASSUMPTION]` marks the unverified;
`[VERIFIED]` marks an executed check with date.

## 0. Tree-state caveats (read first — they qualify everything below)

1. **HEAD is `8ab2201`, not `be0c844` as the brief states.** One commit landed after the
   brief was written: "Fixes from the dual pre-push review" (`git log --oneline -5`,
   2026-12-09 12:20:36 +0100). It is audit-relevant: it moved the README/init.sh/smoke
   agent counts 16 → 17 and marked the plan's stale root-doc rule superseded
   (`git show --stat 8ab2201`; plan line 662 now carries the `[superseded 0.10.0: …]`
   marker). This audit is against `8ab2201` + the working tree.
2. **The kit working tree is NOT clean: `workflow/skill/dev-workflow/SKILL.md` carries a
   STAGED, uncommitted +4-line edit** (Acceptance line, Trivial-change exemption, Memory
   scopes, Portability — `git diff --cached --stat` → `1 file changed, 4 insertions(+)`;
   file mtime 12:33:15, index mtime 12:39, both 2026-12-09; HEAD commit is 12:20:36).
   This auditor ran no `git add`; the first `git status --short` of this session (≈12:2x)
   was clean, so a concurrent actor staged it mid-audit. Consequences: (a) every
   `init.sh --doctor` run in this audit compared deployed files against the DIRTY working
   tree — §3.2 below re-verifies against committed HEAD where it matters; (b)
   `scripts/release.sh`'s clean-tree gate (CHANGELOG.md:16) blocks any P3 work until the
   owner commits or reverts these lines (OQ8). The 4 lines contain no rung names — zero
   impact on the rename map itself.
3. Repos audited: kit `dev-workflow-kit` (repo-relative)
   (VERSION `0.10.0`, tags through `v0.10.0`… latest release tag `v0.9.7` + unreleased
   0.10.0 work committed — `git tag` shows v0.10.0 exists), bench
   `ai-model-bench` (repo-relative; HEAD `42aa7a5`),
   the global deploy `~/.config/opencode/`, and the 11 project installs under
   `<projects-dir>/`.

---

## 1. Deliverable 1 — the complete `renamed` map draft

### 1.1 The current roster, reconciled from `roster/models.json` [VERIFIED 2026-12-09]

`roster/models.json` `"global"` (lines 22-99) has exactly **17 keys**; `ls
roster/global-agent/*.md | wc -l` → **17**; the deployed set
`~/.config/opencode/agent/` → the **same 17 names** (ls, 2026-12-09); the global lock
lists exactly 17 `agent/*.md` keys (`jq '.files | keys'
~/.config/opencode/.dev-workflow-kit-lock.json`). Bodies: 17/17 deployed == kit working
tree (strip-diff loop over `^(model|variant):|^# Model family:`, the `_body_hash` strip
of init.sh:968 — zero DIFF lines, 2026-12-09).

Additionally, `models.json` still carries the **top-level project map** (lines 2-21:
`impl`, `review`, `explore`, `design-review`, `deep`) — §3.6 said to remove it at P3; it
has NOT been removed, and `deep` now exists in BOTH scopes (top-level line 18-21 and
global line 44-47; LEADERBOARD.html:33 states this explicitly). `roster/global-agent/`
contains **no** `strong-design-review-alternative2.md` (deleted in P0, CHANGELOG.md:305).

### 1.2 The map: every current rung → its §4.1 target name

§4.1's grid (plan lines 585-594) read literally, cell by cell. "was X" annotations are
the plan's own rename statements. Result: **6 global renames, 11 global names unchanged,
1 cross-scope rename (project `explore` → global `cheap-explore`), 1 new seat
(`arbiter`), 4 project seats retired.**

| # | Current rung (models.json global key == file name) | §4.1 target | Plan cite | Status |
|---|---|---|---|---|
| 1 | `cheap-code` | `cheap-code` | :587 (code/cheap cell) | unchanged |
| 2 | `strong-code` | `strong-code` | :587 | unchanged |
| 3 | `strong-code-alternative` | **`alt-code`** | :587 "(was `strong-code-alternative`)" | RENAME |
| 4 | `strong-code-alternative2` | **`deep-code`** | :587 "(was `strong-code-alternative2`)" | RENAME |
| 5 | `cheap-design` | `cheap-design` | :588 | unchanged |
| 6 | `strong-design` | `strong-design` | :588 | unchanged |
| 7 | `strong-design-alternative` | **`alt-design`** | :588 "(was …)" | RENAME |
| 8 | `strong-design-alternative2` | **`deep-design`** | :588 "(was …)" | RENAME |
| 9 | `cheap-design-review` | `cheap-design-review` | :589 | unchanged |
| 10 | `strong-design-review` | `strong-design-review` | :589 | unchanged |
| 11 | `strong-design-review-alternative` | **`alt-design-review`** | :589 "(was …)" | RENAME |
| — | (`strong-design-review-alternative2`) | *slot* "**vacant → STOP**" | :589 | already deleted in P0 — not a current rung; stays in `retired` for the scan |
| 12 | `cheap-review` | `cheap-review` | :590 (code-review row) | unchanged |
| 13 | `strong-review` | `strong-review` | :590 | unchanged |
| 14 | `strong-review-alternative` | **`alt-review`** | :590 "(was …)" | RENAME |
| 15 | `strong-review-alternative2` | **`deep-review`** | :590 "(was …)" | RENAME |
| 16 | `cheap-mech` | `cheap-mech` | :591 (mech row, cheap cell) | unchanged |
| 17 | `deep` | `deep` | :593 (advisor row "`deep` opus (J1/J3)") | unchanged NAME; semantics disputed → OQ2 |
| +A | (project seat `explore`, models.json:10-13, `workflow/agent/explore.md`) | **`cheap-explore`** (new global file) | :592 "(new)", :577 (disposition row) | cross-scope: ADD global seat + RETIRE project seat → OQ4 |
| +B | (none) | **`arbiter`** (new global file) | :594 (special seat row), D-A16 :94-97 | ADD |

Count check against plan :596: "19 rungs = 6 cheap + 4 strong + 4 alt + 4 deep + 1
arbiter" — post-map: cheap = {code, design, design-review, review, mech, explore} = 6;
strong = 4 (names unchanged); alt = {code, design, design-review, review} = 4; deep =
{deep-code, deep-design, deep-review, deep(advisor)} = 4; + arbiter = **19** ✓. The
arithmetic still closes on today's tree even though the composition of "17" shifted since
the plan was written (plan-era 17 included `strong-design-review-alternative2` and had no
global `deep`; today's 17 is the mirror image — CHANGELOG.md:305 removal, :25 promotion).

### 1.3 `renamed` / `retired` draft for `models.json` (§3.3, plan :385-386)

```json
"renamed": {
  "strong-code-alternative": "alt-code",
  "strong-code-alternative2": "deep-code",
  "strong-design-alternative": "alt-design",
  "strong-design-alternative2": "deep-design",
  "strong-design-review-alternative": "alt-design-review",
  "strong-review-alternative": "alt-review",
  "strong-review-alternative2": "deep-review",
  "explore": "cheap-explore"
},
"retired": ["impl", "review", "design-review", "strong-design-review-alternative2"]
```

Notes on the draft:
- `"explore": "cheap-explore"` is **cross-scope** (a top-level project key becomes a
  `"global"` key). It belongs in `renamed` (not `retired`) so orphan messaging at the 11
  project `--update`s can say "renamed to the global `cheap-explore`" instead of a bare
  removal — but see OQ4 and §2/D3: no code reads `renamed` today.
- `"deep"` (project seat) is deliberately **absent from both lists**: the NAME `deep`
  stays alive as the global advisor rung (models.json:44-47, global-agent/deep.md), so it
  cannot be a retired token; the project seat's removal is a scope deletion, handled by
  orphan removal (init.sh:1984-2034) with hand-written messaging ("use the global `deep`
  rung"). Putting `deep` in `retired` would poison the retired-name scan against the live
  global seat.
- `strong-design-review-alternative2` is already hard-seeded into
  `RETIRED_NAME_PATTERNS` (init.sh:352); keeping it in `retired` preserves that check
  when the list becomes generated (init.sh:348-350 comment: "P3 generates this list from
  the models.json renamed/retired maps").
- Scan-token hazard the generator must respect: `\b` matches across hyphens, so
  `\breview\b` hits inside `cheap-review`, `\bexplore\b` inside `cheap-explore`. The
  retired project names (`impl`, `review`, `explore`, `design-review`) may only be
  scanned as CONTEXT tokens (backticked `` `review` ``, `agent/review.md`,
  `subagent_type: "review"`) exactly as plan :698-701 prescribed — never as bare
  word-boundary tokens. `grep -E` has no lookbehind; the patterns must be
  `(^|[^-[:alnum:]])review($|[^-[:alnum:]])`-style or context-anchored.
- The 11 unchanged names need no entries; §3.3's `tier`/`function`/`description`/`next`
  fields (plan :382-385) must be added for ALL 19 (see D1 — none exist today).

### 1.4 The brief's "grid does NOT name" examples — checked, all three dissolve

The brief asked to flag current rungs the §4.1 grid does not name, suggesting
`cheap-mech`, the `*-alternative2` terminals and `cheap-design-alternative`. Verified
against the grid text:
- **`cheap-mech` IS named** — plan :591, mech row, cheap cell ("`cheap-mech` dsflash | —
  | — | —"), and counted in the "6 cheap" of :596. No open question. (The grid's *model*
  annotation "dsflash" is stale — the seat is hy4-flash since 0.9.6, models.json:31-34 —
  but names, not model notes, drive the map; see D15.)
- **Every `*-alternative2` terminal IS named** with an explicit target: :587
  (`deep-code`), :588 (`deep-design`), :590 (`deep-review`); the fourth
  (`strong-design-review-alternative2`) is not a current rung — deleted in P0
  (CHANGELOG.md:305), its slot marked "vacant → STOP" at :589.
- **`cheap-design-alternative` does not exist** in the tree — not a models.json key
  (lines 22-99), not a file (`ls roster/global-agent/`). The brief's example maps to
  nothing; the nearest real names (`cheap-design`, `strong-design-alternative`) are both
  grid-named.

So: **no current rung is unnamed by §4.1.** The genuine open questions are different ones
— collected here with leans:

### 1.5 Open questions for the owner (with this auditor's lean)

- **OQ1 — `deep-design-review` vs the "vacant → STOP" cell.** The grid (:589) leaves the
  design-review deep slot vacant, but 0.9.7 shipped an OWNER-APPROVED (direction adopted,
  NOT activated) proposal for an additive post-review rung named exactly
  `deep-design-review`, name decision CLOSED (docs/plans/2026-12-06-deep-design-review-proposal.md:3;
  CHANGELOG.md:23). Activation is gated on an owner-validated bench + registration
  (proposal :3, :13, :26). **Lean:** P3 ships the slot vacant (19 rungs); the grid cell
  gains an annotation "pending J4 activation (deep-design-review proposal, bench-gated)"
  so the rename does not pre-empt it; when activated later the count becomes 20. The
  proposal's own target path `workflow/agent/deep-design-review.md` (proposal :11) is
  WRONG post-P3 (that directory is retired by §3.6) — activation must land in
  `roster/global-agent/`. The proposal knows it reopens the R3/arbiter-rejection decision
  (proposal :17); the reconciliation is clean: the rung is OFF-ladder (human-authorized,
  end-of-cycle), so the ladder's vacant→STOP semantics survive untouched.
- **OQ2 — the `deep` advisor row's semantics (J1/J3 vs the shipped consult).** Plan
  :593 labels the advisor "`deep` opus (J1/J3)" and §8-P3 :858 lists "`deep.md` (J1/J3)"
  as P3 work. But `roster/global-agent/deep.md` ALREADY EXISTS (promoted in 0.9.7,
  CHANGELOG.md:25) with different, owner-ruled semantics: a human-authorized,
  off-the-escalation-ladder bounded consult (deep.md:5,13; RULES.md:13 R7;
  fragments/leaderboard-seats.json:91 "a human-authorized consult, not a rung"). J3
  (terminal escalation, plan :137) now lives in the `deep-*` terminal rungs
  (leaderboard-seats.json:115, :163 "the ladder ends at the human"); J1 stays SKIP until
  Δ is measured (plan :135, R2, P4). **Lean:** P3 keeps the shipped deep.md verbatim;
  the §4.1 advisor row is re-labelled "consult (human-authorized)"; §8-P3's "`deep.md`
  (J1/J3)" task is struck as superseded-by-0.9.7. Rewriting deep.md back to J1/J3 text
  would undo an owner ruling (0.9.7 + R7).
- **OQ3 — `cheap-mech`'s `next` field.** The grid gives mech no ladder neighbours (:591),
  but the shipped rationale routes ambiguous work sideways: "genuinely ambiguous work
  leaves the mech rung entirely and goes to cheap-code" (leaderboard-seats.json:67).
  §3.3's schema (`next` = "ladder successor or `stop`", plan :384) has no sideways case.
  **Lean:** `"next": "cheap-code"` with the description stating it is a redirect, not an
  escalation; owner to confirm the schema reading.
- **OQ4 — `explore` → `cheap-explore`: rename or retire+new?** The brief calls it a
  rename; plan :577 calls `cheap-explore` a "**new seat**" with `[ASSUMPTION: a global
  explore would collide with opencode's built-in subagent; not verified]`. That
  assumption is now **RESOLVED [VERIFIED 2026-12-09]**: the owner's global
  `~/.config/opencode/opencode.jsonc` defines inline agents `build, explore, plan`
  (`jq '.agent | keys'` — an inline `explore` really exists), so the prefixed name
  `cheap-explore` is confirmed necessary, and `init.sh`'s shadow check (init.sh:1165
  `warn_shadowed_agents`, file-driven) will not fire on it. **Lean:** classify as a
  cross-scope RENAME in the `renamed` map (better orphan messaging at the 11 project
  updates), physically a new global file derived from `workflow/agent/explore.md` (which
  already carries `edit: deny`, explore.md:5, matching plan :577's requirement).
- **OQ5 — project `deep` retirement messaging.** §3.6 :467-468 says "`deep` moves into
  `"global"`" — already half-true since 0.9.7 (both scopes carry it, models.json:18-21 +
  :44-47). P3 deletes the project copy; the 5 project-agent orphans need per-name
  messaging (impl/review/design-review → "retired, the global roster covers this";
  explore → "renamed to global `cheap-explore`"; deep → "retired here, use the global
  `deep` rung"). **Lean:** as stated; it requires the `renamed`-aware orphan messaging of
  D3 to exist first.
- **OQ6 — phases D/C/E/B have no definition in either repo.** TODO.md:10-13 carries
  one-line labels only ("D — global-only", "C — RULES routing: the FULL rules system",
  "E — bounded hygiene", "B — fallbacks"); be0c844's message calls them "v2.1 phases"
  but plan v2.1 uses P0-P6; `rg "global-only|bounded hygiene|RULES routing"` over kit
  docs/, scratch/ and the whole bench repo finds no defining document (2026-12-09).
  Phase A is inferable (the 0.10.0 scrub — `scratch/phase_a_scrub.py`, TODO.md:17).
  **[UNVERIFIABLE from the repos]** what B/C/D/E contain. **Lean** (from labels alone,
  owner to confirm): D ≡ P3's global-first distribution half (§3.2/§3.6/§3.7 — belongs
  INSIDE 1.0.0, atomic with the rename migration wave); C = full consumer-project rules
  routing (rename-independent — no shipped template contains rung names, `rg -nw
  "impl|explore|design-review" workflow/templates/*.md` → 0 hits — so C can land after
  1.0.0 safely); E = bounded hygiene sweep (land AFTER the rename, or the sweep runs
  twice); B = fallbacks ≡ §3.5 `--local-roster` (land inside P3 but AFTER the rename
  core, so local rosters are born with the new names — see §5). **This is the one place
  this audit expresses doubt**: the sequencing answer for C/E/B is conditional on a
  definition only the owner has.
- **OQ7 — the arbiter's model.** D-A16 ruled `gemini-4-argon`, "provisional until the
  next catchup campaign" (plan :96, :247). Since then the 2026-12-04 campaign REMOVED
  argon from its only roster seat (strong-design-review-alternative → inkling-2-small,
  leaderboard-seats.json:179 "replaced gemini-4-argon high on the 2026-12-04 evidence").
  Argon survives only as a reserved `prices` entry (models.json:129-137, rates null).
  **Lean:** ship `arbiter` on the ruled gemini-argon (an owner ruling stands until
  re-ruled; D-A10 says seat changes ride the eval track), mark it provisional in the
  fragment `why` text exactly as the plan does, and note the consequence: with NO
  gemini-family producer or reviewer anywhere on the roster [VERIFIED: families = claude,
  hy4, inkling, minimax, muse, qwen, ultramarine — `jq '[.global[] | .family_hint] |
  unique'`], the D-A18 admissibility check `family(arbiter) ∉ {producer, reviewer}`
  passes for EVERY current pair — the plan's example at :213-215 ("inadmissible … exactly
  those whose reviewer is `alt-design-review` (argon)") is stale and must be rewritten
  (D16). Owner may alternatively re-derive the seat from 2026-12-04 data at P3.
- **OQ8 — the staged SKILL.md edit (§0.2).** Owner must commit or revert it before any
  P3/release work: `scripts/release.sh` enforces a clean tree (CHANGELOG.md:16 records
  the opencode.jsonc ignore was added precisely so that gate passes). Not a design
  question, a gate blocker discovered by this audit.
- **OQ9 — retired-name scan scope.** Plan :696-702 + init.sh:359-362 scan
  skill/templates/agent-prompts/global-prompts/hook. Post-0.10.0 the rename-bearing
  surfaces ALSO include `roster/MODELS.md` (31 old-name hits), README.md (8),
  `roster/fragments/leaderboard-seats.json` (23), `LEADERBOARD.html` (11),
  `scripts/smoke.sh` (2 hardcoded paths, :377-378) and the bench's
  `harness/check-decoupling.py` (second repo). Generated regions are already protected by
  `build.sh --check`; the hand-written narratives are not protected by anything.
  **Lean:** extend the scan file list to MODELS.md, README.md, fragments/, scripts/, and
  LEADERBOARD.html's hand region, with whitelist entries for legal mentions (the plan's
  whitelist-as-file idea, :701-702, is today an empty in-script array, init.sh:356 — keep
  it in-script, populate it). Decide at P3; either way it is an owner-visible choice
  because a wider scan means more whitelist maintenance.

---

## 2. Deliverable 2 — plan-vs-tree drift (every §3.3/§3.5/§3.6/§4.1/§4.2 mechanism reference that 0.9.x/0.10.0 moved)

Format: **plan says** (line) → **tree requires** (path:line). All tree facts verified
2026-12-09.

- **D1. §3.3's generator does not generate what §3.3/§4.2 claim.** Plan :389-392: build.sh
  writes "each agent's frontmatter (`description`, permissions rails) and its ladder line
  … the MODELS.md grid table and per-role model lines"; :610 (§4.2): "Generated by
  `roster/build.sh` from the `renamed` map: agent filenames, frontmatter, ladder lines,
  MODELS.md grid." Tree: `roster/build.sh` generates exactly four things (build.sh:8-29):
  the compact MODELS.md two-table region (:104-133), the LEADERBOARD.html seat-table
  region (:184-197), `roster/injected-preview.md` (:200-225), and the review-checklist
  splice into 5 REVIEW_TARGETS (:52-58). Frontmatter `description:` and permission blocks
  are hand-written in each prompt; ladder lines ("the next step is
  strong-code-alternative, then strong-code-alternative2", strong-code.md:24) are
  hand-written outside markers; agent FILENAMES are derived by `ls` (:85-91), not written.
  The plan itself half-knows this (the R1-deviation note at :394 — "the rich 4-tier grid
  stays hand-written until the models.json restructure (P3)") but §4.2's sentence was
  never re-based. **Requires:** either land the `tier/function/description/next` schema +
  description/ladder-line generation BEFORE the rename (sequencing S1, §5) — making the
  rename a pure data edit — or accept ~17 hand-edited prompt bodies inside the rename
  commit. Strong lean: S1 first; it also fixes D24 for free.
- **D2. §3.3's per-rung fields do not exist.** Plan :382-385: each rung gains `tier`,
  `function`, `description`, `next`, `vacant`. Tree: every `global` entry carries only
  `model`/`variant`/`family_hint` (models.json:23-98); no `renamed`, no `retired`, no
  `tier`/`function`/`description`/`next` anywhere in the file. Vacancy today is expressed
  by ABSENCE (no key, no file for deep-design-review) — build.sh's loops are file/key
  driven, so a `vacant: true` key with no file would be invisible to `agent_names()` and
  a keyless file renders "(no model entry)" (:127-128). **Requires:** the schema addition
  is unbuilt P3-pre work; vacancy stays absence + `next: "stop"` on `alt-design-review`
  (plan :602-603 accepts either representation).
- **D3. §3.3's consumers of `renamed`/`retired` are unbuilt.** Plan :385-386: the maps
  "feed orphan messages and the retired-name scan". Tree: `rg renamed init.sh` → only the
  comment at :348-350 ("P3 generates this list from the models.json renamed/retired
  maps"); `RETIRED_NAME_PATTERNS` is a hardcoded 2-element array (:351-354);
  `update_orphans` decides purely on kit-source existence (:2011 `[[ -e "$src" ]] &&
  continue`) and reports a generic removal (:2029) with no rename guidance. **Requires:**
  P3 builds map→pattern generation + map→orphan-message; the mechanism can land BEFORE
  the rename with neutral data (sequencing S2). Note the plan's §3.4-5 wording "moved to
  `-prev`" (:426-427) is superseded by the shipped behavior: orphans are COPIED to
  `dev-workflow-kit-backup/<UTC timestamp>/` then removed (init.sh:2024-2032;
  CHANGELOG.md:226-228); `-prev` exists only for global diverged-body overwrites
  (CHANGELOG.md:229-230).
- **D4. The 0.10.0 leaderboard machinery is a new, fail-closed rename surface the plan
  never saw.** Plan §4.2 (:608-613) lists: filenames, frontmatter, ladder lines, MODELS.md
  grid, SKILL.md, README, prompt bodies, lock keys. Tree adds
  `roster/fragments/leaderboard-seats.json` — its `global` keys (:44-181), its `order`
  array (:182-200), and its hand-written `why` narratives (23 old-name hits, e.g. :99
  "Fallback … strong-code-alternative … strong-code-alternative2", :41/:91 "cheap →
  strong → alternative", :179 "the former `alternative2` seat was deleted") — plus root
  `LEADERBOARD.html` (11 hits: the generated rows AND the hand-written note at :33 "five
  project seats and seventeen global-agent seats; `deep` exists in both scopes" and the
  snapshot line :32). `check_lb_seats` (build.sh:142-162) DIES when fragment keys/order
  and `roster/global-agent/*.md` filenames diverge (:147, :152, :156, :160), and
  `init.sh --global` refuses to deploy while `build.sh --check` fails (init.sh:520-524).
  **Requires:** the rename is FORCED atomic across {models.json keys, 6 filenames,
  fragment keys, fragment `order`, regenerated artifacts} — a partial rename cannot even
  be deployed. This is stronger than the plan's "one table edit + one release" (:44-45);
  the table edit is now four coordinated edits. The fragment narratives and the
  LEADERBOARD.html hand note are hand-side surface to add to §4.2's list.
- **D5. `REVIEW_TARGETS` hardcodes rung filenames inside build.sh itself.**
  build.sh:52-58 lists `strong-review-alternative.md`, `strong-review-alternative2.md`
  (and `workflow/agent/review.md`). **Requires:** the rename edits build.sh code, not just
  data (alt-review/deep-review paths); the project-agent retirement (§3.6) must remove
  the `workflow/agent/review.md` entry in the same commit that deletes the file, or
  `check_markers` dies (:73-76) and every gate fails.
- **D6. §4.2's hand-side list is incomplete for the tree.** Beyond plan :611-613
  ("SKILL.md routing text, README roster list/counts, prompt bodies"), the rename touches:
  `roster/MODELS.md` hand regions — the 4-tier grid with OLD tier column names
  "alternative | alternative2" (:243-250), Two-scopes (:51-78, incl. the disjointness rule
  :69-73 that §3.5 :444-446 says P3 rewrites), Escalation semantics (:346-352
  "`-alternative2` rung"), the `-alternative` lineage exception (:235-237, :423-433), the
  variant lists (:386-396) — 31 old-name hits total; `scripts/smoke.sh`:377-378 (two
  hardcoded `strong-code-alternative*` paths); README:143-159 (file tree), :203 ("seventeen
  … agents" + the full name list), :65 ("21 kit-shipped agent files" — ALREADY stale
  today: 17+5 = 22 files, missed by 8ab2201's count sweep; becomes 19 post-P3); root
  TODO.md:8 (names the rename); and the bench repo (§D17). SKILL.md's surface is SMALLER
  than the plan implied: it contains zero `strong-*-alternative` rung names (rg → 0 hits);
  its rename-relevant lines are `explore` (:23, :90), `review` (:66), `explore,
  design-review` (:91) and the arbitration sentence (:73) — all project-seat retirements
  or the arbiter seat, not the tier renames.
- **D7. §5A.3's retired-name scan: scope, whitelist shape and token hazards moved.** Plan
  :696-702: patterns "generated from `retired` + `renamed` keys", whitelist FILE holding
  "CHANGELOG, `renamed` map, `docs/history/`", files = "shipped skill, templates, agent
  prompts, `workflow/hooks/pre-commit.sh`". Tree: the scan exists (0.9.0,
  CHANGELOG.md:216) but covers skill dir + templates dir + `workflow/agent/*.md` +
  `roster/global-agent/*.md` + hook (init.sh:359-362) — NOT MODELS.md, README, fragments,
  LEADERBOARD.html, root docs or scripts/ (see OQ9); the whitelist is an in-script array,
  empty (init.sh:356), not a file; CHANGELOG/docs-history are simply outside the scan, so
  no whitelist entries are needed for them today. Post-evals-removal the old `evals/`
  corpus is GONE from the kit (CHANGELOG.md:11-13) — the scan can no longer accidentally
  sweep eval fixtures, but the mirror gate now lives in the bench repo (D17). Hyphen/`\b`
  hazard per §1.3. **Requires:** P3 decides the scope (OQ9) and keeps context-token
  discipline.
- **D8. §3.6's models.json surgery is half-done and now build.sh-coupled.** Plan :467-470:
  "the top-level project map (`impl`…`deep`, models.json:2-23) is removed; `deep` moves
  into `"global"`; … Lock regex (init.sh:260, :267, :279) gains `methods` and `skills`."
  Tree: the map is at models.json:2-21 and still shipped; `deep` already ALSO exists in
  `"global"` (:44-47, since 0.9.7) — the "moves" is done, the removal is not. The cited
  init.sh lines are stale: the lock namespace lives at init.sh:321
  (`^(agent|skill|CONVENTIONS|RULES)`) + `LOCK_KEY_MANIFEST` :417 + `_lock_key_kind` :242.
  `skill/` (singular) is ALREADY in the namespace, so the global-skill install needs no
  namespace change; `methods` is P4 work (plan :366). Removal additionally requires:
  build.sh tolerates an empty project section (fragment must keep `"project": {}` — the
  jq guard `has("project")` at build.sh:67 only tests key presence, and `check_lb_seats`'s
  project loop :145-148 is a no-op on zero seats — so fragment edit suffices, no build.sh
  code change [VERIFIED by code read]); init.sh `self_check` required-paths (:288
  `workflow/agent`, :313-314 glob-nonempty assertion), derived-keys loop (:326-328),
  `AGENT_SRC_DIR` project branch (:657) and every project-agent install/update loop
  (:1168, :2075, :2304, :2417, :2626); MODELS.md Two-scopes (:51-78); LEADERBOARD.html
  hand note (:33); README (:5, :29, :55, :65, :208 "Project wins"); SKILL.md (:66 `review`
  fallback, :91).
- **D9. §3.6's "9 projects" is 11.** Plan :471-472: "The 9 projects with
  `dev-workflow.json` (V2 G10) are migrated by the owner, one `--update` each." Tree:
  CHANGELOG.md:46-47 (0.9.6): "`init.sh --update` run on all 11 kit-installed projects";
  `find <projects-dir> -maxdepth 4 -name dev-workflow.json` →
  exactly 11 (2026-12-09, full list §3.2). **Requires:** every owner-migration count in
  the re-based plan reads 11.
- **D10. §3.6 precondition 1: half-verified, and the directory spellings differ.** Plan
  :450-463 + :376-377 `[ASSUMPTION: opencode 1.19.6 loads skills/ from the config dir —
  owner-reported]`; the decision table speaks of project `.opencode/skills/dev-workflow/`.
  Tree: the kit deploys the project skill to `.opencode/skill/` **singular**
  (init.sh:2315, :2430, :2634; lock key `skill/dev-workflow/SKILL.md`), while the global
  config dir uses `skills/` **plural** — and global skills/ loading is now
  **[VERIFIED 2026-12-09 live]**: `~/.config/opencode/skills/` holds 11 skill dirs
  (cppgraph, masora, hyperframes*, media-use…) and cppgraph/masora are active in this very
  session's available-skills list. No global `dev-workflow` skill exists yet (same ls) —
  no collision today. Still unverified: project-vs-global precedence for same-named
  skills, and whether opencode loads the project SINGULAR `.opencode/skill/` at all
  [ASSUMPTION — it has been the kit's shipped path since pre-0.9 and owners report the
  skill working, but no direct test in this audit]. **Requires:** precondition 1's
  experiment must test the exact spellings (singular project vs plural global) before the
  decision-table branch is chosen; the plan text should stop writing
  `.opencode/skills/`.
- **D11. §8-P3's "`deep.md` (J1/J3)" is superseded — the file exists with different
  ruled semantics.** See OQ2. Plan :858 vs roster/global-agent/deep.md (0.9.7,
  CHANGELOG.md:25), RULES.md:13, leaderboard-seats.json:91.
- **D12. §8-P3's "`arbiter.md` (J2 …)" — the seat is missing while its BOOKKEEPING already
  shipped.** SKILL.md:73 routes contested majors "to arbitration only when admissible …
  counts toward the 2-per-task arbitration bound" and the INPROGRESS template carries the
  `deep-gate` + `arbitration` decision-log shapes (workflow/templates/INPROGRESS.md:59-66,
  shipped 0.9.0 per CHANGELOG.md:214). No `arbiter` seat exists (models.json, global-agent/,
  fragment — zero hits). **Requires:** P3 ships arbiter.md + the models.json key
  (gemini-4-argon per D-A16/OQ7, family `gemini`, `next: stop`, function `arbiter`) +
  fragment entry + order slot, or the shipped skill text keeps routing to a phantom.
  The admissibility runtime check (plan :207-215) lands in SKILL.md routing + the prompt.
- **D13. §8-P3's "`cheap-explore.md`" — donor exists, collision assumption resolved.**
  Plan :577 + §10 :957. Donor `workflow/agent/explore.md` already has `edit: deny` +
  read-only bash prose (:5, :13-14); seat is hy4-flash (models.json:10-13, 0.9.6
  re-seat — the plan's "dsflash" annotation is dead, deepseek provider-retired,
  CHANGELOG.md:32-33). Inline global `explore` exists in the owner's config (OQ4) →
  prefixed name mandatory. **Requires:** new file + global key + fragment + order; the
  project `explore` seat retires in the D8 stack.
- **D14. §3.2's install table is stale on three rows.** Plan :363-371: skills global
  "(generated)" — NOT shipped: global mode deploys "Roster agents only — the config
  directory has no skill/hook/rules" (init.sh:2310-2311); `scratch-workflow` skill — does
  not exist (`ls workflow/skill/` → dev-workflow only); `--local-roster` — no such flag in
  the arg parser (init.sh:448-483); methods dirs — absent (P4). Usage component row:
  shipped ✓ (0.9.0, CHANGELOG.md:241-246; lock `usage_enabled: true`, `components:
  ["roster"]` — jq on the global lock). **Requires:** P3's real work list = global skill
  install machinery + scratch-workflow authoring + `--local-roster`, none of which exists;
  the plan reads as if scaffolding were further along.
- **D15. §4.1's model annotations and family arithmetic are stale (informational, but
  dangerous if copied).** Grid :585-594 annotates haiku/minimax/1017/sonnet/argon/qwen/
  dsflash/opus; count note :597-600 says "distinct model ids = 8 … family_hint values =
  5". Tree post-0.9.6 overhaul (CHANGELOG.md:30-51): 11 distinct global model ids, 7
  families (`jq '[.global[] | .model] | unique | length'` → 11; family_hints → claude,
  hy4, inkling, minimax, muse, qwen, ultramarine). deepseek/1017/dsflash are
  provider-retired; argon left the roster. **Requires:** the re-based §4.1 keeps NAMES
  only; every model cell is re-read from models.json at execution time; the D-A10 "~5
  families" ruling now describes 7 — the ruling's principle (no seat change without the
  eval track) stands, the number is history. NO seat may be re-seated as a side effect of
  the rename (the rename is name-only; seats ride the bench track).
- **D16. §2.3's admissibility example is stale.** Plan :213-215 names alt-design-review
  "(argon)" as today's inadmissible reviewer family. Tree: that seat is inkling-2-small
  (models.json:95-98; leaderboard-seats.json:179); with arbiter = gemini and no gemini
  seat anywhere, EVERY dispute pair is currently admissible. **Requires:** rewrite the
  example when arbiter ships (OQ7).
- **D17. The bench repo is a live cross-repo rename surface; plan :10-14 says the
  opposite.** Plan scope: "`ai-model-bench:` is out of scope … this is a historical design
  document, not a live eval index" — written when evals lived IN the kit. Post-0.10.0 the
  bench is a separate public repo (CHANGELOG.md:11) whose LIVE gate
  `harness/check-decoupling.py` hardcodes the kit's rung vocabulary: RUNG_TOKENS :26-35 —
  all 17-ish current names PLUS `deep-consult` PLUS the not-yet-existing
  `deep-design-review` — and a VOCAB regex catching `` `deep` ``/`` `explore` `` (:36-43);
  archives are frozen out of scope (:8-9, :90). After a kit rename, new names (`alt-*`,
  `deep-code`, `arbiter`, `cheap-explore`) would leak into bench live pages UNDETECTED —
  the gate silently degrades; kit's `git revert` does not revert the bench. **Requires:**
  a companion bench commit at P3 adding the new tokens (lean: keep old tokens too — they
  still catch leaks of retired vocabulary; cost is a few lines). Bench
  `docs/HISTORY/workflow-v2.1-bench-sections.md:42` already anticipates the rename
  rendering ("`alt-review` (was `strong-review-alternative`)") — frozen archive, no
  action.
- **D18. Root-doc rule + allowlist.** Plan :662-663 ("root may hold only README.md and
  CHANGELOG.md … self-check fails on any other name") — already marked superseded in the
  plan itself (8ab2201). Tree: allowlist = README, CHANGELOG, AUTONOMOUS-RUN ("until P3
  moves it"), RULES, TODO, INPROGRESS (init.sh:378-387; CHANGELOG.md:15). AUTONOMOUS-RUN.md
  still sits at the kit root, untracked + gitignored (.gitignore:16; `git ls-files` →
  empty; `git check-ignore -v` → the rule). **Requires:** P3 executes §5's split
  (plan :619-624): move the remainder to `scratch/`, then shrink the allowlist to 5 —
  a self-check edit inside the P3 stack. The kit's own RULES/TODO/INPROGRESS (W4, e69313a)
  are permanent root citizens and must be added to the scan-whitelist thinking (OQ9):
  TODO.md:8 will legally mention old names while P3 is in flight.
- **D19. §3.7's `--only=pr-review` drop (D-A6) is still pending.** Plan :478-480 + :921.
  Tree: the flag lives on (init.sh:462-476 parser, :559/:563-568 component logic, :417
  manifest entry `skill/pr-review/<file>`, :330-334 self-check derivation, help :184/:204/:226)
  while `workflow/skill/pr-review/` does not exist. **Requires:** dead-code drop — safe
  BEFORE the rename (name-independent), shrinks the P3 diff.
- **D20. §3.4-1's overrides file must learn the rename.** Plan :408-415: overrides keyed
  by agent name, applied over models.json. Tree: `OVERRIDES_FILE` = next to the lock
  (init.sh:664); the global overrides file does NOT exist today (ls 2026-12-09) — zero
  live keys to migrate. Plan is silent on renaming override keys. **Requires:** P3's
  installer applies the `renamed` map to overrides keys at `--update --global` (one jq
  pass), else a future pre-rename override silently stops matching. Cost today: none;
  correctness: needed.
- **D21. §3.3's injection/strip shared constant — shipped, with the plan's own caveat.**
  Plan :402-404 (seat 2, §5A.4). Tree: `INJECTED_KEYS=("model:" "variant:" "# Model
  family:")` with `_INJECTED_LINE_RE` derived from it (init.sh:425-429); the injector side
  still names keys as literals by design (:419-424 comment). `set_agent_model` now at :863
  (plan cited :639), `_body_hash` at :968 (plan cited :656-658), bootstrap verdict at
  :1610-1626 (plan cited :1212-1222), hook parking at :1452-1490 (plan cited :1044),
  jq requirement checks at :673/:2052/:2261 (plan cited :437). **Requires:** the re-based
  plan's line citations are ALL stale; this audit's §1.3/D-list citations supersede them.
- **D22. §5/§6-G7's `roster/templates/AGENTS.fragment.md` never landed.** Plan :773
  ("3-line fragment, merged by hand"). Tree: `ls roster/` → no `templates/` dir. The
  owner's global `~/.config/opencode/AGENTS.md` mentions only UNCHANGED names
  (`cheap-code`, `cheap-review`, `cheap-mech` — rg 2026-12-09), so the rename does not
  force an AGENTS.md edit; the fragment remains unbuilt optional work. **Requires:** no
  P3 action; record as not-landed so 1.0.0 packaging does not assume it.
- **D23. §8-P4/D-A8's "today's project `deep`" is stale wording.** Plan :880: Δ
  measurement "runs … before P3, with today's project `deep`". Tree: the global `deep`
  seat exists (0.9.7) with the same model (opus, models.json:18-21 == :44-47); the
  project deep retires at P3. **Requires:** the measurement (still not run — no
  T-G13-2 artifact anywhere in kit docs/) can ride EITHER deep; re-base the sentence to
  "the `deep` seat (global since 0.9.7)" so P4 does not block on a retired file.
- **D24. Prompt bodies carry PRE-EXISTING seat drift the rename must not launder silently.**
  0.9.6 re-seated models but descriptions were not all refreshed: strong-code.md:4 says
  "(minimax, xhigh)" — the seat is inkling-2-small, no variant (models.json:48-51);
  strong-review.md:4 says strong-code's output is "(minimax family)" — it is inkling;
  strong-design-review-alternative.md:13 calls strong-design-alternative "a claude-family
  rung" — it is qwen (models.json:81-85), contradicting its own :13 tail ("authored by
  minimax … or qwen …, never by an inkling rung"). (695c69d fixed MODELS.md narratives,
  not prompt bodies.) **Requires:** if S1 lands (generated `description`), these die
  automatically; otherwise they are hand-fixes inside the rename prose stack — and either
  way the re-based plan should record that the rename release is the moment these are
  corrected, with reviewed diffs (RULES.md R1/R10 pipeline + gates).
- **D25. The "prefer those — you are the fallback" clause dies globally-first.** 16 of 17
  global prompts carry "If the project ships the kit's pipeline agents (`.opencode/agent/`),
  prefer those — you are the fallback …" in their `description:` (rg -l, 2026-12-09; all
  except deep.md). After §3.6 retires the project agents, the clause is false everywhere;
  README:208's "Project wins" paragraph and MODELS.md:73-78's two-scope story die with it
  (§3.5 :444-446 already prescribes the replacement rule: "a name resolves to exactly one
  file per project; local wins" — which post-retirement only applies to `--local-roster`).
  **Requires:** description regeneration (S1) or a 16-file hand edit inside the rename
  prose stack; README/MODELS.md rewrites in the same release.
- **D26. The global lock baseline is stale (0.9.7) entering P3.** `jq .kit_version` on
  `~/.config/opencode/.dev-workflow-kit-lock.json` → `"0.9.7"` while VERSION = 0.10.0;
  `--doctor --global` reports "a --update is due" (info line, doctor sweep 2026-12-09).
  Bodies are identical (§1.1) so nothing is broken, but orphan removal treats "the lock
  entry" as "the only proof of kit origin" (init.sh:1976-1977). **Requires:** run
  `--update --global` BEFORE the rename deploys (sequencing S5) so every P3-installed name
  is lock-proven and the rollback's orphan machinery (R2 below) has clean baselines. The
  11 project locks are likewise all 0.9.7 (doctor sweep) — their `--update` happens as
  part of the P3 migration wave anyway.

---

## 3. Deliverable 3 — installed-projects inventory + customization state

### 3.1 Global deploy (`~/.config/opencode/`) [all VERIFIED 2026-12-09]

| Item | State |
|---|---|
| `agent/*.md` | 17 files, exactly the kit's 17 global names; **17/17 bodies identical** to the kit working tree (strip-diff, §1.1); injected `model:` distribution matches models.json (3× hy4-flash, 3× opus, 2× haiku, 2× inkling, 1× each minimax-m3p1/muse/qwen3p8-2p4t/qwen3p8-max/qwen4-max/ultramarine/sonnet) |
| siblings | **zero** `.dev-workflow-kit-new`, zero `-prev` (glob → no matches) — the P0-era 17 stale siblings are gone (CHANGELOG.md:279-284) |
| lock `.dev-workflow-kit-lock.json` | `kit_version "0.9.7"` (stale vs 0.10.0 → D26), schema `version 1`, `usage_enabled true`, `components ["roster"]`, exactly 17 `agent/*.md` keys — no orphans, no out-of-pattern keys |
| overrides `dev-workflow-kit.overrides.json` | **absent** (D20: zero live keys to migrate at rename) |
| `skills/` | 11 dirs (cppgraph, masora, hyperframes ×8, media-use); **no dev-workflow, no scratch-workflow** — the §3.6 global-skill collision risk is currently nil; global skills/ loading verified live (D10) |
| `opencode.jsonc` | inline `agent` block with keys `build, explore, plan` — an inline **`explore`** exists (OQ4: `cheap-explore` prefix confirmed necessary); no inline entry collides with any current or planned kit roster name |
| usage data | `~/.local/share/dev-workflow-kit/usage/` per §3.8 (not re-audited here; recorder shipped 0.9.0, CHANGELOG.md:241-246) |

### 3.2 Project installs — the 11 kit-installed projects

Discovery: `find <projects-dir> -maxdepth 4 -name
dev-workflow.json` + `-name .dev-workflow-kit-lock.json` → the same 11 roots (2026-12-09;
a -mindepth 5 sweep found nothing beyond the kit's own template). Matches
CHANGELOG.md:46-47 ("all 11 kit-installed projects"). Plan §3.6's "9 projects" (:471) is
superseded (D9). The kit itself and the bench are NOT kit-installed (no dev-workflow.json,
no lock at either root — ls, 2026-12-09; CHANGELOG.md:15 "No workflow installs into the
kit itself").

Method note: the `init.sh --doctor` sweep below ran against the DIRTY kit working tree
(§0.2), so its "SKILL.md body differs" lines for the 9 byte-equal projects are artifacts
of the staged +4 lines; the clean verdict is the `git show HEAD:` byte-compare column.

| Project | lock kit_version | lock-managed files | root workflow docs present | `.opencode/agent/` | Customization state (verified) |
|---|---|---|---|---|---|
| AmstradCPC/Frank | 0.9.7 | CONV, 5 agents, hook, skill | TODO INPROGRESS CHANGELOG DESIGNS CONV SPEC dwj | 5 kit | SKILL == kit@HEAD. **Parked hook** `.git/hooks/pre-commit.dev-workflow-kit` (doctor: identical to kit hook; user hook active) |
| AmstradCPC/Pete | 0.9.7 | CONV, RULES, 5 agents, hook, skill | + RULES | 5 kit | SKILL == kit@HEAD. **CONVENTIONS.md customized** (doctor: kit-authored part differs) + parked `CONVENTIONS.md.dev-workflow-kit-new` |
| AmstradCPC/rakiz80 | 0.9.7 | CONV, 5 agents, hook, skill | no CONV on disk | 5 kit | SKILL == kit@HEAD. **CONVENTIONS.md MISSING** (doctor: tracked file missing; `--update` restores) |
| Audio/AudioDataFusion | 0.9.7 | CONV, RULES, 5 agents, hook, skill | no DESIGNS | 5 kit | **SKILL.md diverged from EVERY kit tag v0.8.0–v0.9.7** (tag-diff loop → no match; pre-0.9.0-era body: description lacks DESIGNS.md) + parked `SKILL.md.dev-workflow-kit-new` (itself ≠ current kit — stale sibling, 138 diff lines vs deployed). Origin unknown — treat as §3.6 "customized" |
| Audio/AutoHQStemization | 0.9.7 | CONV, 5 agents, hook, skill | no DESIGNS | 5 kit | SKILL == kit@HEAD; clean |
| <projects-dir>/Masora | 0.9.7 | CONV, 5 agents, hook, skill | no DESIGNS | 5 kit | **SKILL.md diverged from every tag** (as ADF; 173 diff lines vs its parked stale sibling) + `CONVENTIONS.md.dev-workflow-kit-new` + CONV kit-part customized. Treat as §3.6 "customized" |
| <projects-dir>/cppgraph | 0.9.7 | CONV, 5 agents, hook, skill | no DESIGNS | 5 kit **+ user-owned `precommit-check.md`** (not in lock — untouched by any kit machinery) | SKILL == kit@HEAD; clean |
| <projects-dir>/redwood | 0.9.7 | CONV, RULES, 5 agents, hook, skill | no DESIGNS, no SPEC | 5 kit | SKILL == kit@HEAD. **CONVENTIONS.md customized** + parked `-new` sibling |
| RSU_ESPP | 0.9.7 | CONV, RULES, 5 agents, hook, skill | full set | 5 kit | SKILL == kit@HEAD; clean |
| javaduck.2025 | 0.9.7 | CONV, **CONVENTIONS.python.md**, 5 agents, hook, skill (RULES NOT lock-managed) | full set incl. RULES.md on disk | 5 kit | SKILL == kit@HEAD. **`RULES.md.dev-workflow-kit-new` sibling parked while RULES.md is NOT in the lock** — an unmanaged leftover (doctor reports no RULES drift); owner triage: merge-or-delete the sibling |
| rakiz.netfr | 0.9.7 | CONV, RULES, 5 agents, hook, skill | full set | 5 kit | SKILL == kit@HEAD; clean |

Aggregate facts feeding the §3.6 decision table:
- **All 11 locks sit at kit_version 0.9.7** → `--update` due everywhere before/within the
  P3 wave (D26).
- **Project agents: 55 copies, ZERO customized** (doctor reported no agent drift in any
  project; agents are byte-managed via the lock). §3.6's "untouched → removed" branch
  applies to ALL of them — the "customized → kept, warned" branch has no instances.
- **Skill copies: 9 untouched** (byte-equal to kit@HEAD) → decision-table "removed" row;
  **2 diverged with unknown origin** (AudioDataFusion, Masora — no tag match, unresolved
  stale `-new` siblings) → "customized" row → D-A19 auto-move to `-prev` + warn (once the
  mechanism is BUILT — it does not exist today: init.sh `-prev` logic covers global roster
  bodies only, CHANGELOG.md:229-230; the project-skill migration move is unbuilt P3 work).
  Owner pre-triage recommended: confirm nothing project-specific lives in those 2 bodies
  before P3 flips them aside.
- **CONVENTIONS.md customized in 3** (Pete, Masora, redwood; kit-authored part differs +
  `-new` siblings) — NOT a P3 blocker (conventions stay project-owned in every branch of
  §3.6) but the siblings are pending manual merges the owner should clear so `--update`
  output stays readable during the migration wave.
- **Edge cases for the migration runbook:** rakiz80's missing CONVENTIONS.md (restore on
  first `--update`); Frank's parked hook (doctor already names the fix); javaduck's
  unmanaged RULES.md + orphan sibling; cppgraph's user agent (kit machinery must never
  touch it — lock-driven design guarantees this, init.sh:1976-1977).
- Per-project P3 touch count: 1 × `init.sh --update` each (orphans the 5 agents into
  `dev-workflow-kit-backup/<ts>/`, removes or `-prev`s the skill copy per the chosen
  branch, restores rakiz80's CONV, refreshes locks to 1.0.0) + 1 × `--update --global`
  machine-wide. That is the whole adopter-side migration.

---

## 4. Deliverable 4 — rollback costing (§8-P3, plan :865-870, re-verified step by step)

Plan rollback text: "`git revert` the P3 commits, then `init.sh --update --global` — the
reverted kit no longer ships the new names, so P1 orphan removal deletes them and the old
names are regenerated; projects: `--update` per project restores from the kit; a
customized skill copy that P3 moved aside is recovered by hand: `mv
.opencode/skills/dev-workflow/SKILL.md.dev-workflow-kit-prev …SKILL.md` (D-A19 …)."

| Step | Verdict post-0.10.0 | Evidence / corrected cost |
|---|---|---|
| R1 `git revert` the P3 commits | **VALID, but costlier than written** | Works only if the P3 stack is self-contained (§5's A–F commits) and NOTHING edited the generated surfaces afterwards. Post-0.10.0 the revert must restore `build.sh --check` green across FIVE artifact families (MODELS.md region, LEADERBOARD.html region, injected-preview, 5 spliced review prompts — build.sh:257-266) plus the fragment keys/order (D4's die-paths) plus build.sh's own REVIEW_TARGETS (D5). If a bench campaign re-seats models.json between 1.0.0 and the rollback, the revert conflicts → manual reconciliation + `roster/build.sh` re-run before ANY deploy (fail-closed gate init.sh:520-524 refuses otherwise). Kit RULES.md:10 (R4 forward-only): the v1.0.0 tag stays; rollback = revert commits only. Versioning policy (plan :115-120 + CHANGELOG template "breaking → major"): un-renaming is itself breaking → the rollback release is **2.0.0**, a second breaking release inside days — the plan's text never priced this. Mitigation: roll back before the next re-seat, or not at all past the first adopted project wave. |
| R2 `--update --global`: orphan removal deletes new names; old names regenerated | **VALID — mechanism confirmed in code** | `update_orphans` (init.sh:1984-2034) removes any lock-proven agent whose kit source vanished (:2011), COPYING it to `dev-workflow-kit-backup/<UTC ts>/` first (:2027-2028), then prunes the key with the entry archived to `lock-entries.jsonl` (:1966). Source-existence-driven → works without any `renamed` map. Wording correction: backups land in the **backup dir, not `-prev`** (plan §3.4-5 :426-427 is superseded — D3). Precondition: the new names must be lock-proven — they will be, the install loop is file-driven (:2626-2628 `lock_record_if_synced` per `AGENT_SRC_DIR/*.md`) — but only if S5/D26 ran first (baselines fresh). Recovery of a removed new-name file: from the backup dir, by hand. |
| R3 projects: `--update` per project restores from the kit | **VALID — count corrected** | 11 projects (D9), not 9. If stack D (project retirement) is reverted too, `workflow/agent/` returns and each `--update` reinstalls the 5 agents; the P3-removal copies survive in each project's backup dir regardless. Cost: 11 manual runs + review of each report. |
| R4 customized skill copy recovered by `mv …-prev` | **VALID — path spelling and mechanism corrected** | The deployed path is `.opencode/skill/dev-workflow/SKILL.md` **singular** (init.sh:2315/:2430), not the plan's `.opencode/skills/…` (D10). Affected projects today: exactly **2** (AudioDataFusion, Masora — §3.2), not hypothetical. And the D-A19 auto-move-to-`-prev` mechanism is UNBUILT (init.sh has no project-skill `-prev` move; `-prev` exists only for global roster overwrites) — P3 must build it before the rollback can rely on it; recovery stays 1 `mv` per project as the plan says. |
| R5 (NEW) bench companion | **not covered by the plan** | The bench's `check-decoupling.py` token update (D17) does not revert with the kit. Harmless direction (extra tokens for names the reverted kit no longer ships only over-block leaks); lean: bench keeps BOTH old and new tokens permanently, so no bench rollback is ever needed. |
| R6 (NEW) clean-tree gate | **not covered by the plan** | `scripts/release.sh` clean-tree check (CHANGELOG.md:16) gates the revert release too; the currently staged SKILL.md edit (OQ8) and any scratch debris must be dispositioned before the rollback path is exercisable. |
| R7 (NEW) overrides keys | **not covered by the plan** | If P3 migrates overrides keys via `renamed` (D20), the revert must run the inverse migration — trivially satisfied by reverting the same code + one `--update --global` (no overrides file exists today, so today's cost is zero). |

Overall: the plan's rollback SHAPE survives 0.10.0 (revert + source-existence orphan
removal is exactly how the shipped code works), but its cost roughly doubles: five
generated artifact families + fragment/order coordination + a 2.0.0-class version bump +
11 (not 9) project runs + an unbuilt-mechanism dependency (R4) + a cross-repo gate that
never rolls back (R5). The cheapest risk reduction is sequencing (§5): make the
point-of-no-return a single small data commit (A) and keep everything before it
revertible without adopter impact.

---

## 5. Deliverable 5 — sequencing recommendation

Principle: separate MECHANISM (name-independent, land early, small diffs) from DATA (the
rename edit, atomic, late) from PROSE (hand text, same release, gated by the scan) from
MIGRATION (owner runs, last). Atomicity is not a preference — build.sh's die-paths
(D4/D5) + the fail-closed deploy gate make a partial rename undeployable by construction;
the only freedom is where the atomic boundary sits.

### 5.1 Lands BEFORE the rename, safely (0.10.x patch/minor releases, each gate-green per RULES.md:16 R10)

- **S0. Owner dispositions the staged SKILL.md edit** (OQ8) — commit or revert; every
  release gate requires it. Also triage the 2 unknown-origin skill bodies (ADF, Masora)
  and javaduck's orphan RULES sibling — cheap now, noise during the migration wave later.
- **S1. models.json schema restructure under CURRENT names** (§3.3 :382-385 minus
  renames): add `tier`/`function`/`description`/`next` to all 17+5 entries; extend
  build.sh to generate the frontmatter `description` and the ladder line between markers
  (D1); regenerate + deploy. This is the plan's own P3 item, pulled forward because it is
  name-independent — and it simultaneously kills D24 (stale family notes) and D25 (the
  16× "prefer those" clause) as generated-text changes. After S1, the rename becomes a
  pure key/file/fragment edit, which is exactly the plan's promise ":44-45 one table edit
  + one release" — restored.
- **S2. `renamed`/`retired` plumbing with neutral data**: keys added to models.json
  (`retired` seeded with `strong-design-review-alternative2`; `renamed` empty),
  init.sh generates `RETIRED_NAME_PATTERNS` from the maps (its own comment :348-350
  prescribes this), orphan messages consume `renamed`, overrides-key migration hook
  (D20). Mechanism lands testable before any name moves.
- **S3. §3.6 precondition-1 experiment** (D10): global skills/ loading is already
  verified live; test precedence (same-named skill in project `.opencode/skill/` singular
  vs global `skills/` plural) and pick the decision-table branch (plan :454-457). Blocks
  stack E only, but do it early — the branch decides whether the global skill can install
  immediately or only after all 11 projects lose their copies.
- **S4. Dead-surface cleanup**: drop `--only=pr-review` (D19/D-A6); fix README:65 count
  (22 today → regenerated prose later); move AUTONOMOUS-RUN.md per §5 + shrink the root
  allowlist (D18 — name-independent); author `scratch-workflow` (D14/G6) if capacity
  allows. Each shrinks the P3 diff.
- **S5. `init.sh --update --global` once** to move the global lock 0.9.7 → current
  (D26/R2 precondition). Bodies are identical, so this is a no-op sync that refreshes
  baselines.
- Optional: `roster/templates/AGENTS.fragment.md` (D22/G7) — never landed, still
  name-safe (only unchanged names appear in the owner's AGENTS.md).

### 5.2 The 1.0.0 (P3) commit stack — each commit leaves self-check + build --check + smoke GREEN

- **A. ATOMIC rename core (the point of no return; one commit):** models.json `"global"`
  key renames ×6 (+ `renamed` map filled) + `git mv` ×6 in roster/global-agent/ +
  leaderboard-seats.json global keys + `order` + build.sh REVIEW_TARGETS + regenerate ALL
  artifacts (MODELS.md region, LEADERBOARD.html, injected-preview, spliced review
  prompts) + scripts/smoke.sh:377-378 paths. New seats MAY ride along (additive and
  check-green in the same commit): `arbiter.md` + key + fragment + order slot (D12/OQ7),
  `cheap-explore.md` + key + fragment + order (D13/OQ4 — donor text from
  workflow/agent/explore.md, seat hy4-flash per models.json:10-13, NOT the plan's dead
  "dsflash" annotation, D15). Post-A: 19 rungs exist; prose still old-named (scan not yet
  armed — that is C's job); deployed roster untouched until `--update --global`.
- **B. Prose rewrite (same release, after A):** MODELS.md hand grid → four tiers
  cheap/strong/alt/deep (:243-250 — or flip it to generated from S1's fields), Two-scopes
  + disjointness rewrite per §3.5 :444-446 (folds with D if D lands same release),
  escalation semantics :346-352, variant lists :386-396; README (tree :143-159, counts
  :203/:65→19, five-agents text :5/:29/:55, "Project wins" :208); LEADERBOARD.html hand
  note :33 + snapshot line :32; prompt-body ladder lines + cost-warning quotes
  ("escalating to alt-code" etc.); SKILL.md :23/:66/:73/:90/:91 (explore→cheap-explore,
  drop `review` fallback, arbiter routing + admissibility sentence per D12/D16); fragment
  `why` narratives (23 hits); plan §2.3 example rewrite lives in THIS doc's rebase, not in
  the frozen plan.
- **C. Installer + scan arming:** retired-name patterns regenerated from the now-filled
  `renamed`/`retired` maps (S2 mechanism), scan-scope decision applied (OQ9), whitelist
  entries for legal mentions (TODO.md, CHANGELOG, docs/history), root allowlist shrunk if
  S4 deferred. C is the gate that PROVES B is complete — self-check fails until the prose
  is clean. Order within the release is therefore forced: A → B → C.
- **D. Project-retirement stack (internally atomic — self-check fails mid-stack):**
  delete workflow/agent/*.md; remove models.json top-level map (models.json:2-21);
  fragment `"project"` → `{}` (build.sh:67 tolerates the empty object; check_lb_seats's
  project loop no-ops — D8); build.sh drops the `workflow/agent/review.md` REVIEW_TARGET
  (D5) + the Project-seats table block; init.sh required-paths :288/:313-314, derived
  keys :326-328, AGENT_SRC_DIR project branch :657, install/update loops, `--only`
  component wording; README/MODELS.md/LEADERBOARD two-scope prose (with B); SKILL.md :66
  already handled in B. D can sit before or after A–C; lean AFTER C so the rename release
  trains in one direction (names first, scope second) and a partial rollback (R1) can
  revert D alone if only the retirement misbehaves.
- **E. Global-skill + legacy migration flip (branch from S3):** global skill install
  machinery (config-dir `skills/dev-workflow/`, lock key reuse — namespace already allows
  `skill/…`, D8), the D-A19 auto-move for customized project copies (build — R4 depends
  on it), applicability first line per plan :374-377. Ship the code in 1.0.0; the FLIP is
  owner-ordered per the decision table: if "global wins/undefined", global skill installs
  only AFTER all 11 project `--update`s removed/moved their copies (plan :459-462).
- **F. `--local-roster` (§3.5, TODO's "B — fallbacks" lean):** AFTER A so local rosters
  are born with new names — never migrate a local roster across the rename. If P3 grows
  too big, F is the one stack that defers cleanly to 1.1.0 (additive, no adopter depends
  on it yet — D14: it does not exist today).
- **Owner migration runbook (post-release, in order):** `--update --global` (renames the
  global 17→19, orphans old names into the backup dir, installs the global skill iff the
  S3 branch allows) → 11 × `init.sh --update <project>` (orphans the 5 project agents
  with backups, removes 9 untouched skill copies, `-prev`s ADF+Masora's, restores
  rakiz80's CONVENTIONS, refreshes locks) → verify with `--doctor` per scope → only then
  the global-skill flip if the branch requires it.
- **Bench companion commit (same day, separate repo, forward-only):** add the new tokens
  to `check-decoupling.py` RUNG_TOKENS/VOCAB (`alt-code`, `alt-design`,
  `alt-design-review`, `alt-review`, `deep-code`, `deep-design`, `deep-review`,
  `arbiter`, `cheap-explore`; keep the old ones — R5).

### 5.3 Where phases C/E/B (TODO.md:10-13) sit relative to 1.0.0 — conditional on OQ6

- **D ("global-only")** ≡ stacks D+E of P3 → INSIDE 1.0.0 (it is the §3.6/§3.7 half of
  the same migration wave; splitting it into a separate release would send adopters
  through two breaking updates instead of one).
- **C ("RULES routing — FULL rules system")** → AFTER 1.0.0. Rename-independent
  (templates carry zero rung names — verified), and consumer-project rules routing does
  not interact with the roster names; nothing in 1.0.0 blocks on it.
- **E ("bounded hygiene")** → AFTER 1.0.0. A hygiene sweep run before the rename would be
  repeated after it (every swept text mentioning rungs changes in A–C); run it once, on
  the new names.
- **B ("fallbacks")** → if it is `--local-roster`/§3.5, it is stack F: inside 1.0.0 after
  A, or 1.1.0 if P3 overflows. If it means per-seat fallback documentation, that already
  shipped (fragment `why` texts carry "Fallback if it regresses" for every seat — e.g.
  leaderboard-seats.json:51, :99, :179) and only the rename-driven narrative refresh (B)
  applies. [ASSUMPTION — OQ6: the letters are undefined in both repos; owner confirms
  before this subsection is acted on.]

### 5.4 What MUST be atomic vs what must NOT

- Must be atomic: A (the fail-closed chain build.sh:142-162 → init.sh:520-524 proves a
  partial rename cannot deploy); D (self-check required-paths fail mid-stack); each of
  S1/S2 internally.
- Must NOT be bundled into A: prose (B), scan arming (C), retirement (D), migration flips
  (E/F) — bundling them makes the R1 revert coarse (all-or-nothing across 11 projects)
  and the review diff unreviewable (RULES.md:7 R1 requires a reviewable pipeline pass).
- Must not happen before S5: any rename deploy (lock baselines, R2 precondition).
- Must not happen before S3's branch decision: the global-skill flip (E).

---

## 6. Delta vs the design being re-based, and confidence

This audit supersedes nothing authored by another agent for this task: per the brief,
auditor #1's output was not read, and no strong-design artifact for the P3 re-base exists
in either tree (the designs being re-based are plan v2.1 itself + TODO.md:8's tracking
entry from be0c844). What this document changes vs plan v2.1, summarized:

1. **The renamed map is now concrete and closed** (§1.2-1.3): 6 global renames + 11
   unchanged + 1 cross-scope rename + 2 additions + 4 project retirements; the brief's
   three suspected unnamed rungs all dissolve against the grid text (§1.4). The plan's
   "19 rungs" arithmetic survives; its composition and model annotations do not (D15).
2. **The rename is no longer "one table edit"** (D1/D4/D5): 0.10.0's leaderboard
   generation made it four coordinated data edits inside one fail-closed gate. The fix is
   sequencing, not scope change: S1 restores the plan's promise by making description and
   ladder lines generated BEFORE names move.
3. **The rename surface grew by five members the plan never listed** (D6/D17):
   leaderboard-seats.json narratives, LEADERBOARD.html hand note, scripts/smoke.sh, the
   root dev-frame docs' whitelist question, and the bench repo's decoupling gate (the
   only cross-repo item — plan :10-14 declared bench out of scope when it was still
   inside the kit).
4. **Two §8-P3 tasks are already done or superseded** (D11/D12/D13): `deep.md` exists
   with different owner-ruled semantics (keep them — OQ2); arbiter and cheap-explore
   remain to ship, with arbiter's bookkeeping (skill text, template log shapes) already
   live and its seat missing — the only place where shipped text currently routes to a
   phantom.
5. **§3.6's migration inputs are now measured, not estimated** (§3): 11 projects (not 9),
   55 untouched project agents, 9 untouched + 2 unknown-origin skill copies, 3 customized
   CONVENTIONS, 1 missing file, 1 parked hook, 1 orphan sibling, 1 user-owned extra
   agent; the "customized agent" branch has zero instances.
6. **The rollback survives in shape, doubles in cost** (§4): source-existence orphan
   removal is exactly right (confirmed in code), but five generated artifact families, a
   2.0.0-class version consequence under the kit's own forward-only + breaking→major
   rules, 11 project runs, an unbuilt `-prev` mechanism, and a never-rolling-back bench
   gate were all absent from the plan's four lines.
7. **Explicit doubt, stated per the escalation contract:** (a) phases C/E/B are
   undefinable from the repos (OQ6) — §5.3 is conditional and must not be executed on my
   lean alone; (b) project-level singular `.opencode/skill/` loading is assumed, not
   tested (D10) — S3 must test it before stack E; (c) the two unknown-origin SKILL.md
   bodies (ADF, Masora) match no release tag — I could not prove they contain nothing the
   owner wants; S0 triage is the owner's, not a script's. Everything else above carries
   file:line or command evidence and was executed on 2026-12-09 against HEAD `8ab2201`
   with the staged-SKILL.md anomaly documented (§0.2).

Ordered execution summary (one line): **S0 → S1 → S2 → S3 → S4 → S5 → (release 0.10.x)
→ A → B → C → D → E → F + bench companion → release 1.0.0 → owner runbook (§5.2) →
post-1.0.0: C, E phases, J4 activation (OQ1), P4 (D23).**
