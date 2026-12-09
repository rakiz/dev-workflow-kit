# P3 re-base audit — FINAL (reconciled, owner-ready)

Date: 2026-12-09. Author: strong-design rung (reconciliation of the alternative-lineage audit
`docs/plans/2026-12-09-p3-rebase-audit-alt.md`, 800 lines, commit `d7ba9c8`, with the apprentice
verification pack `scratch/p3-verification-pack.md`, 276 lines, gitignored).

Baseline of this document: kit `dev-workflow-kit`, HEAD **`e2a5040`**, working tree **clean**,
`VERSION` `0.10.0`. Plan of record: `docs/plans/workflow-v2.1.md` (985 lines). The alt audit was
written against `8ab2201`; two commits landed since (`2b83613` apprentice relay, `e2a5040` command
polish) — §0.3 records what that changes.

Evidence convention (the plan's own, `workflow-v2.1.md:16-19`): every repo fact carries
`file:line` or the command that showed it. `[VERIFIED]` = an executed check on 2026-12-09 against
`e2a5040`. `[PACK]` = verified by the apprentice pack against `8ab2201` and re-checked here where
it mattered. `[ASSUMPTION]` / `[UNVERIFIED]` = stated, never silently assumed.

**What this document is for.** The owner approves the naming (one word per question, §7), then
runs the execution plan (§8) with the gates, the rollback and the relay points already decided.

---

## 0. Reconciliation with the alt audit and the pack

### 0.1 The problem, restated in one verifiable sentence

*Before any agent name changes, the kit must be able to answer, with file:line evidence, (a) the
exact old→new name map for all 17 global roster seats and the 5 project seats, (b) every
plan-vs-tree drift that makes the plan's "one table edit + one release" claim false today,
(c) what each of the 11 installed projects needs at migration time, (d) what a rollback costs —
and the answer must be executable as an ordered, gated plan with no step left to re-decide.*

### 0.2 Corrections applied to the alt audit (all checked here, 2026-12-09)

| # | Alt audit said | FINAL says | Basis |
|---|---|---|---|
| C1 | "6 global renames, 11 global names unchanged" (alt:63, alt:669, alt:762) | **7 renamed, 10 unchanged** | The alt audit's own table lists 7 renames (alt:69-88); `roster/models.json` `global` has 17 keys (verified), 7 of which carry a "was …" target in the grid (`workflow-v2.1.md:587-590`). 7 + 10 = 17. **The brief's refutation #1 is confirmed.** |
| C2 | "4 project seats retired" (alt:64) | **3 retired** (`impl`, `review`, `design-review`, `workflow-v2.1.md:574-576`) + `explore` → renamed to the global `cheap-explore` (:577) + `deep` → scope deletion with the name surviving globally (:578). 5 project keys leave the top-level map. | `workflow-v2.1.md:574-578`; `roster/models.json` top-level keys `impl`, `review`, `explore`, `design-review`, `deep` (verified) |
| C3 | "CONVENTIONS.md customized in 3" (alt:582-585) vs the pack's "10 of 11 differ" | **The audit is right for the question at hand; the pack counted a different unit.** Under the kit's own comparison unit (`_rules_prefix_hash`, `init.sh:1003-1012`), 7 projects have an untouched kit-authored prefix, 2 differ (Pete, Masora), 1 has no marker at all (redwood → whole-file unit), 1 is missing (rakiz80). **Customized = 3.** The pack's "10 of 11" is the *whole-file* comparison (RSU_ESPP is the only byte-identical file) — a different question. | Re-executed here with the kit's exact algorithm (`grep -n -m1 -E '^## Project rules[[:space:]]*$'` + `head -n N \| shasum`), all 11 projects, kit template as baseline. **The brief's refutation #2 does NOT survive verification** — see §4.3. |
| C4 | old-name occurrence counts: MODELS.md 31, fragment 23, LEADERBOARD.html 11, README 8 (alt:626-334) | **MODELS.md 39, fragment 27, LEADERBOARD.html 20, README 15, `scripts/smoke.sh` 2, `roster/build.sh` 2, prompt bodies 30 across 12 files, SKILL.md 0** | Re-counted here with one pattern (`strong-code-alternative2?\|strong-design-alternative2?\|strong-design-review-alternative2?\|strong-review-alternative2?`, occurrences, not lines) |
| C5 | LEADERBOARD.html snapshot line at `:32` (alt:311) | snapshot line is **`:30`**; the hand note is `:33` (verified) | `sed -n '30,35p' LEADERBOARD.html` |
| C6 | HEAD `8ab2201`; tree dirty with a staged SKILL.md edit; OQ8 = release blocker (alt:16-32, :241) | HEAD **`e2a5040`**, tree **clean**; the staged edit landed in `2b83613` → **OQ8 is resolved**; the alt audit's §0.2 caveat is obsolete | `git log --oneline -6`, `git status --short` (empty), `git log -- workflow/skill/dev-workflow/SKILL.md` |
| C7 | "the rename becomes a pure data edit" after S1 (alt:638-645, alt:281) | **Not reachable at the alt audit's price.** Generating the frontmatter `description` and the ladder line requires inserting generated-marker pairs into 17 prompt files — the same file set the rename touches. Split: **S1a** (data + generated MODELS.md tier grid) lands; **S1b** (frontmatter/ladder-line generation) defers to 1.1.0. | `roster/global-agent/*.md` — only the 5 review prompts carry generated markers today (`grep -ln "BEGIN GENERATED"`, verified); `roster/build.sh:52-58` `REVIEW_TARGETS` |
| C8 | redwood = "CONVENTIONS.md customized + parked `-new` sibling" (alt:564) | **NEW edge case, and it is NOT an overwrite risk:** redwood's `CONVENTIONS.md` has **no `## Project rules` marker** → `init.sh:1904-1906` takes the whole-file branch → `update_body_3way` sees a body that differs from both the kit and the lock baseline → in project mode it is **never overwritten** (`init.sh:1687-1689`, "locally customized … never overwritten"). The consequence is the opposite of a data-loss risk: the file is **frozen** — the kit part never updates again and the doctor's drift line keeps firing. | `grep -n -m1 -E '^## Project rules'` on redwood's file (no hit) vs the kit template (marker at line 45); `init.sh:1900-1907`, `:1645-1690` |
| C9 | §5.1 "S1 … add tier/function/description/next to all 17+5 entries" (alt:639) | **17 global seats only** — the 5 project seats are deleted at P3; giving them tier fields is work that dies with them. | `roster/models.json` top-level project map is removed at P3 (`workflow-v2.1.md:467-470`) |

### 0.3 What the two new commits changed (facts the alt audit could not see)

- `2b83613` — the apprentice-master relay landed in `workflow/skill/dev-workflow/SKILL.md`
  (Acceptance line, Trivial-change exemption, Memory scopes, Portability, relay rule). **The
  working tree is clean**, so `scripts/release.sh`'s clean-tree gate (`scripts/release.sh:39-40`,
  `:47`) no longer blocks P3 work — the alt audit's OQ8 is closed.
- `e2a5040` — command-polish change in the `/apprentice` flow.
- **Consequence for the migration wave:** the kit's `SKILL.md` differs from the 0.9.7 baseline by
  `+7/−1` (`git diff v0.9.7 HEAD -- workflow/skill/dev-workflow/SKILL.md`). The 9 project skill
  copies that are byte-equal to their 0.9.7 install are therefore **stale-but-untouched**: a
  `--update` today rewrites all 9 of them. "Untouched" and "up to date" are different facts; the
  decision table in §4.2 uses *untouched* (customization), not *up to date*.

### 0.4 Pack verdicts carried forward (fact-checked, not endorsed)

The pack's factual premises are kept; its *projections* and *recommendations* are not (the pack
itself marks them UNVERIFIABLE — pack:223, :225-230). Where the pack and this document differ,
this document's own executed check wins.

---

## 1. Deliverable 1 — the corrected rename map

### 1.1 The roster snapshot [VERIFIED 2026-12-09]

- `roster/models.json` top-level keys: `impl`, `review`, `explore`, `design-review`, `deep`,
  `global`, `prices`. The `global` object has **exactly 17 keys**; `roster/global-agent/` has
  **17 files**; the deployed `~/.config/opencode/agent/` has **17 files**; the global lock has
  **17 `agent/*.md` keys** (lock `kit_version` is `0.9.7` — stale vs `VERSION` 0.10.0, D26).
- 11 distinct global model ids, 7 `family_hint` values (claude, hy4, inkling, minimax, muse, qwen,
  ultramarine). **No gemini family on the roster** (relevant to OD-6).
- `roster/fragments/leaderboard-seats.json`: `global` = the same 17 names, `order` = the same 17
  names in row order, `project` = 5 entries (`impl`, `review`, `explore`, `design-review`, `deep`)
  with bench narratives.
- `roster/build.sh` is **file-driven**: `agent_names()` (`:85-91`) globs `roster/global-agent/*.md`;
  `project_seats()` (`:99-101`) reads the models.json top-level keys.

### 1.2 The 7 renames (global scope)

| # | Current name (models.json key = file name) | Target | Grid cite | Tier | Notes |
|---|---|---|---|---|---|
| 1 | `strong-code-alternative` | **`alt-code`** | plan:587 "(was `strong-code-alternative`)" | alt | file `roster/global-agent/strong-code-alternative.md` |
| 2 | `strong-code-alternative2` | **`deep-code`** | plan:587 | deep | terminal |
| 3 | `strong-design-alternative` | **`alt-design`** | plan:588 | alt | |
| 4 | `strong-design-alternative2` | **`deep-design`** | plan:588 | deep | terminal |
| 5 | `strong-design-review-alternative` | **`alt-design-review`** | plan:589 | alt | family = design-review |
| 6 | `strong-review-alternative` | **`alt-review`** | plan:590 | alt | family = review |
| 7 | `strong-review-alternative2` | **`deep-review`** | plan:590 | deep | terminal |

Every target above occurs **literally** in the grid (`workflow-v2.1.md:587-591`) — none is an
invented name. `git mv` targets: 7 files under `roster/global-agent/`.

### 1.3 The 10 unchanged global names

`cheap-code`, `strong-code`, `cheap-design`, `strong-design`, `cheap-design-review`,
`strong-design-review`, `cheap-review`, `strong-review`, `cheap-mech`, `deep`.

`cheap-mech` **is** grid-named (`plan:591`, the mech row) and is counted in the "6 cheap" of
`plan:596` — the brief's suspicion that the grid omits it is unfounded. All three `*-alternative2`
terminals are grid-named with explicit targets (`plan:587`, `:588`, `:590`); the fourth
(`strong-design-review-alternative2`) is **not a current rung** — deleted in P0
(`CHANGELOG.md:305`), its cell reads "**vacant → STOP**" (`plan:589`). `cheap-design-alternative`
**does not exist** anywhere in the tree (not a models.json key, not a file) — it maps to nothing.

`deep` keeps its name in the grid (`plan:593`, advisor row) but its *semantics* are superseded by
0.9.7 (OD-9) and its *name* is the one live naming question (OD-1).

### 1.4 The 2 new seats

| Seat | Target | Cite | Body donor | Seat (model) |
|---|---|---|---|---|
| arbiter | **`arbiter`** | plan:594, D-A16 plan:95 | new prompt | `gemini-4-argon` per D-A16 ("standalone seat `arbiter`, gemini-argon, provisional until the next catchup campaign") — **provisional**, see OD-6 |
| cheap-explore | **`cheap-explore`** | plan:577, plan:592, plan:957 | `workflow/agent/explore.md` (already `edit: deny`, read-only bash prose, `:5`, `:13-14`) | `hy4-flash` (`models.json` project `explore` seat) — **not** the plan's dead "dsflash" annotation (D15) |

### 1.5 The 5 project seats that leave the top-level map

| Project seat | Disposition | Replacement |
|---|---|---|
| `impl` | **retired** (plan:574) | `cheap-code` (plus the red/green evidence block and the RULE-DEVIATION line ported, plan:574) |
| `review` | **retired** (plan:575) | `cheap-review` + §2.3's two escalation triggers |
| `design-review` | **retired** (plan:576) | `cheap-design-review` (verdict line ported) |
| `explore` | **renamed** → global `cheap-explore` (plan:577) | `cheap-explore` |
| `deep` | **scope deletion** — the name survives as the global advisor (plan:578) | the global `deep` seat (or OD-1's `deep-consult`) |

### 1.6 The `renamed` / `retired` maps for `roster/models.json`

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

Two constraints on this block that the implementer must not break:

1. **`deep` must not appear in `retired`.** The name survives as the global advisor seat
   (`roster/global-agent/deep.md`); a retired token would poison the retired-name scan against
   live prose. The project seat's removal is a scope deletion handled by orphan removal
   (`init.sh:1984-2034`).
2. **Token discipline in the scan.** `\b` matches across hyphens in `grep -E`, so `\breview\b`
   hits inside `cheap-review` and `\bexplore\b` inside `cheap-explore`. The retired project names
   (`impl`, `review`, `design-review`) must be scanned only as **context** tokens — `` `review` ``,
   `agent/review.md`, `subagent_type: "review"` — exactly as `plan:698-701` prescribes, never as
   bare word-boundary tokens. `grep -E` has no lookbehind: use
   `(^|[^-[:alnum:]])review($|[^-[:alnum:]])`-style anchoring.

### 1.7 The count check (plan:596)

Post-map: cheap = {code, design, design-review, review, mech, explore} = 6; strong = 4;
alt = {code, design, design-review, review} = 4; deep = {deep-code, deep-design, deep-review,
deep|deep-consult} = 4; + arbiter = 1 → **19 rungs**. The arithmetic closes. Today's 17 is the
mirror image of the plan-era 17 (P0 removed `strong-design-review-alternative2`, `CHANGELOG.md:305`;
0.9.7 promoted `deep` into the global scope, `CHANGELOG.md:25`).

### 1.8 The `models.json` schema addition (`plan:381-386`)

Each of the **17 global** seats gains `tier` (cheap|strong|alt|deep), `function`
(code|design|design-review|review|mech|explore|advisor|arbiter), `description` (routing sentence)
and `next` (ladder successor or `stop`). Today every seat carries only `model`/`variant`/
`family_hint` — no `tier`, no `function`, no `description`, no `next`, no `renamed`, no `retired`
anywhere in the file (verified). Vacancy is expressed by **absence** (no key, no file for
`deep-design-review`): the generator is file-driven (`build.sh:85-91`), so a `vacant: true` key
without a file is invisible to it — which is exactly what makes OD-2 safe.

---

## 2. Deliverable 2 — the corrected plan-vs-tree drift list

Format: **plan says** → **tree requires**. Verdict column = status of the *factual* claim.
"Requires" = the change P3 must make.

| ID | Plan | Tree | Requires | Verdict |
|---|---|---|---|---|
| D1 | `plan:389-392`, `plan:610` — build.sh writes each agent's frontmatter (`description`, permission rails) and its ladder line, plus the MODELS.md grid | `roster/build.sh` generates exactly four things: the compact MODELS.md table (`:104-133`), the LEADERBOARD.html seat table (`:184-197`), `roster/injected-preview.md` (`:200-225`), and the reviewer-checklist splice into 5 `REVIEW_TARGETS` (`:52-58`). Frontmatter `description` and permission blocks are hand-written (e.g. `roster/global-agent/cheap-code.md:4-12`); ladder lines are hand-written prose in the body (`roster/global-agent/strong-review.md:55`); filenames are derived by `ls` (`:85-91`) | Either (a) land the schema + a generated MODELS.md tier grid first (**S1a**, recommended), or (b) accept ~17 hand-edited prompt bodies inside the rename commit. The plan half-knows this (`plan:394`) but `plan:610` was never re-based. | [VERIFIED] generator scope; [PACK] ladder-line example |
| D2 | `plan:381-385` — per-rung `tier`/`function`/`description`/`next`/`vacant`; `renamed`/`retired` maps | absent from `roster/models.json` (verified) | schema addition is unbuilt P3 work; vacancy = absence (+ `next: "stop"` on `alt-design-review`, `plan:602-606` accepts either representation) | [VERIFIED] |
| D3 | `plan:385-386`, `plan:425-428` — the maps feed orphan messages and the retired-name scan | `grep -n renamed init.sh` → only the comment at `init.sh:348-350`; `RETIRED_NAME_PATTERNS` is a hardcoded 2-element array (`init.sh:351-354`); `update_orphans` decides purely on kit-source existence (`init.sh:2011`) and reports a generic removal (`init.sh:2029`) | P3 builds map→patterns and map→orphan-message; the mechanism can land BEFORE the rename with neutral data. **Correction:** the plan's "moved to `-prev`" (`plan:426-427`) is superseded — orphans are COPIED to `dev-workflow-kit-backup/<UTC ts>/` then removed (`init.sh:2024-2032`); `-prev` exists only for global diverged-body overwrites (`CHANGELOG.md:229-230`) | [PACK] VERIFIED |
| D4 | `plan:608-613`, `plan:44-45` — the rename surface is "one table edit + one release" | `roster/fragments/leaderboard-seats.json` (`global` keys, `order` array, hand-written `why` narratives — 27 old-name occurrences) + root `LEADERBOARD.html` (20 occurrences, incl. the hand note `:33`). `check_lb_seats` (`build.sh:142-162`) **dies** when fragment keys/`order` and the filenames diverge (`:147`, `:152`, `:156`, `:160`); `init.sh --global` refuses to deploy while `build.sh --check` fails (`init.sh:520-524`) | the rename is FORCED atomic across {models.json keys, 7 filenames, fragment `global` keys, `order`, regenerated artifacts}; the fragment's `project` becomes `{}` (build.sh:67 needs the key present, `:145-148` no-ops on zero seats) | [PACK] VERIFIED |
| D5 | implied by `plan:610` | `roster/build.sh:52-58` `REVIEW_TARGETS` hardcodes `strong-review-alternative.md`, `strong-review-alternative2.md`, `workflow/agent/review.md`; `check_markers` (`:71-80`) dies on a missing target | the rename edits build.sh **code**, not just data; the project-agent retirement must remove the `workflow/agent/review.md` entry in the same commit that deletes the file | [VERIFIED] |
| D6 | `plan:611-613` — hand-side list: SKILL.md routing, README roster list/counts, prompt bodies | `roster/MODELS.md` (39 occurrences; the 4-tier grid's column headers are literally `alternative \| alternative2` at `:243`; two-scope story `:51-78`; escalation semantics `:346-352`; variant lists `:386-396`), `README.md` (15; `:65` says "21 kit-shipped agent files" — already stale, 17+5=22; `:203` lists the 17 roster names, 7 of them renamed), `LEADERBOARD.html` (20), `roster/fragments/leaderboard-seats.json` (27), `scripts/smoke.sh:375-381` (2 rung paths + `workflow/agent/impl.md` + `workflow/agent/deep.md`), `roster/build.sh:52-58`, prompt bodies (30 occurrences across 12 files), root `TODO.md:8`, `LEADERBOARD.html:30` (snapshot line). **SKILL.md contains 0 old global names** (verified) — its rename-relevant lines are the *project* seats (`explore`, `review`) and the arbiter sentence | widen the hand-side list to the above | [VERIFIED] |
| D7 | `plan:696-702` — scan patterns from `retired`+`renamed`, whitelist FILE, scan = skill/templates/agent-prompts/global-prompts/hook | scan exists (`init.sh:359-362`) over `workflow/skill` + `workflow/templates` + `workflow/agent/*.md` + `roster/global-agent/*.md` + `workflow/hooks/pre-commit.sh`; whitelist is an **in-script empty array** (`init.sh:356`); patterns are 2 hardcoded regexes (`init.sh:351-354`) | P3 decides the scope (OD-8) and keeps context-token discipline (§1.6) | [PACK] VERIFIED |
| D8 | `plan:467-470`, `plan:366` — remove the top-level project map; `deep` moves into `global`; the lock regex gains `methods`/`skills` | the map is still shipped (`roster/models.json` top-level, 5 keys); `deep` is **already** in both scopes since 0.9.7; the lock namespace is `^(agent\|skill\|CONVENTIONS\|RULES)` (`init.sh:321`) — `skill/` is already allowed, `methods` is P4 (`plan:366`); `init.sh:288` (required path), `:313-314` (glob-nonempty assertion), `:326-328` (derived keys), `:657` (`AGENT_SRC_DIR`), and the install/update loops all assume the project agents exist | removal also touches: the project-agent install/update loops, `MODELS.md` two-scope regions, `README:5/:29/:55/:208`, `SKILL.md:66/:91`, `LEADERBOARD.html:33` | [PACK] VERIFIED for the tree facts |
| D9 | `plan:471-472` — "The 9 projects with `dev-workflow.json`" | **11** (`CHANGELOG.md:46-47`; re-scanned here) | every owner-migration count reads 11 | [VERIFIED] |
| D10 | `plan:450-451`, `plan:376-377`, `plan:956` — opencode loads `${CONFIG}/skills/`; which of a project `.opencode/skills/` and a global `skills/` wins | the kit deploys the project skill to `.opencode/skill/` **singular** (`init.sh:2315`, `:2430`, `:2634`); the global config dir uses `skills/` plural — 11 skill dirs live there (the plan itself marks this row "unverifiable here", `plan:956`), none of them `dev-workflow`; global skill loading is observed live (cppgraph, masora, hyperframes, media-use are in this session's skill list) | precondition 1's experiment must test the exact spellings before the branch is chosen; the plan text should stop writing `.opencode/skills/` | [PACK] VERIFIED for the spellings; **precedence still [UNVERIFIED]** |
| D11 | `plan:858` — "`deep.md` (J1/J3)" is P3 work | `roster/global-agent/deep.md` already exists (promoted 0.9.7, `CHANGELOG.md:25`) with owner-ruled semantics: human-authorized, off-ladder, bounded consult (`RULES.md:13` R7; the fragment `why` for `deep` says "a human-authorized consult… deliberately off the escalation ladder") | strike `plan:858`'s J1/J3 task as superseded; keep the shipped file (OD-9) | [PACK] PARTIALLY VERIFIED (the file and its semantics exist; the rule line is `RULES.md:13`) |
| D12 | `plan:207-215`, `plan:594` — the `arbiter` seat + admissibility check | the seat is **missing** (0 hits for `arbiter` in `roster/models.json`, `roster/global-agent/`, the fragment) while its **bookkeeping already shipped**: `workflow/skill/dev-workflow/SKILL.md:73` routes contested majors "to arbitration only when admissible", and `workflow/templates/INPROGRESS.md:59-66` carries the `deep-gate` + `arbitration` log shapes | P3 ships `arbiter.md` + key + fragment entry + `order` slot + the admissibility runtime check; **or** the shipped skill keeps routing to a phantom. The plan's example at `plan:213-215` ("inadmissible … exactly those whose reviewer is `alt-design-review` (argon)") is **stale** — that seat is inkling-2-small and no gemini seat exists | [VERIFIED] |
| D13 | `plan:577`, `plan:957` — a new global `cheap-explore` | donor `workflow/agent/explore.md` already has `edit: deny` + read-only bash prose (`:5`, `:13-14`); the seat is `hy4-flash`; the plan's "dsflash" annotation is dead (provider-retired). The owner's global `~/.config/opencode/opencode.jsonc` defines inline agents `build, explore, plan` → an inline **`explore` really exists**, so the prefixed name is mandatory (the alt audit's `[ASSUMPTION]` is **resolved**) | new global file + key + fragment entry + `order` slot; the project `explore` seat retires in the D8 stack | [PACK] VERIFIED for the donor/seat; the inline-`explore` collision was resolved by the alt audit's `jq` on the owner's config |
| D14 | `plan:363-371` — the install table | skills global "(generated)": **not shipped** — global mode deploys "Roster agents only — the config directory has no skill/hook/rules" (`init.sh:2310-2311`); `scratch-workflow` does not exist (`workflow/skill/` holds only `dev-workflow`); `--local-roster` is not in the arg parser (`init.sh:453-489`); methods dirs are P4. Usage component: shipped ✓ (0.9.0) | P3's real work list = global skill install machinery + `scratch-workflow` + `--local-roster` — none exists today | [PACK] PARTIALLY VERIFIED |
| D15 | `plan:585-600` — model annotations and "8 distinct model ids / 5 family_hints" | 11 distinct model ids, 7 families (verified); deepseek/1017/dsflash are provider-retired; argon left the roster (it survives only as a reserved `prices` entry with null rates) | the re-based §4.1 keeps **names only**; every model cell is re-read from `roster/models.json` at execution time. **No seat may be re-seated as a side effect of the rename** | [PACK] VERIFIED |
| D16 | `plan:213-215` — the admissibility example | the `alt-design-review` seat is inkling-2-small; **no gemini family exists on the roster** | rewrite the example when arbiter ships (OD-6): with no gemini seat, *every* current dispute pair is admissible | [PACK] VERIFIED |
| D17 | `plan:10-14` — "`ai-model-bench` is out of scope" | the bench is a **separate live repo** (HEAD `42aa7a5`) whose gate `harness/check-decoupling.py:26-35` hardcodes the kit's rung vocabulary (`RUNG_TOKENS`: all current names **plus `deep-consult` plus `deep-design-review`**) and a `VOCAB` regex (`:36-43`) catching `` `deep` ``/`` `explore` `` | a companion bench commit at P3 adding the new tokens (`alt-code`, `alt-design`, `alt-design-review`, `alt-review`, `deep-code`, `deep-design`, `deep-review`, `arbiter`, `cheap-explore`) — **keep the old tokens too**; they still catch retired-vocabulary leaks. `docs/HISTORY/workflow-v2.1-bench-sections.md:42` already anticipates the rendering ("`alt-review` (was `strong-review-alternative`)") — frozen archive, no action | [PACK] VERIFIED |
| D18 | `plan:662-663` (root-doc rule) — already marked superseded in the plan | the allowlist is 6 names (`init.sh:378-387`): README, CHANGELOG, AUTONOMOUS-RUN ("until P3 moves it"), RULES, TODO, INPROGRESS. `AUTONOMOUS-RUN.md` is at the kit root, **untracked + gitignored** (`.gitignore:16`; `git ls-files` → empty) | P3 executes `plan:619-624` (move the remainder to `scratch/`) and shrinks the allowlist to 5 — a self-check edit inside the P3 stack | [PACK] VERIFIED |
| D19 | `plan:478-480`, `plan:921` — drop `--only=pr-review` | the flag is live on a **non-existent** `workflow/skill/pr-review/`: parser `init.sh:462-479`, help `:184/:204/:226`, manifest `LOCK_KEY_MANIFEST` `:421`, self-check derivation `:334-337`, component logic `:563/:572`, update step `:1911-1913` | dead-code drop — **safe BEFORE the rename** (name-independent); it shrinks the P3 diff | [PACK] VERIFIED |
| D20 | `plan:408-415` — the overrides file is keyed by agent name | `OVERRIDES_FILE` sits next to the lock (`init.sh:664`); **no global overrides file exists today** → zero live keys to migrate. The plan is silent on renaming override keys | P3's installer applies the `renamed` map to override keys at `--update --global` (one `jq` pass). Cost today: zero; correctness: needed (also for the rollback, R7) | [PACK] VERIFIED |
| D21 | `plan:402-404`, `plan:437`, `plan:639`, `plan:656-658` — the injection/strip shared constant | shipped: `INJECTED_KEYS` + derived `_INJECTED_LINE_RE` (`init.sh:425-429`); the injector names keys as literals by design (`:419-424`); `set_agent_model` is at **:863**, `_body_hash` at **:968** | the plan's line citations are stale; this document's citations supersede them | [PACK] VERIFIED |
| D22 | `plan:773` — `roster/templates/AGENTS.fragment.md` | `roster/templates/` does not exist; the owner's `~/.config/opencode/AGENTS.md` mentions only **unchanged** names (`cheap-code`, `cheap-review`, `cheap-mech`) → the rename does not force an AGENTS.md edit | no P3 action; record as not-landed so 1.0.0 packaging does not assume it | [PACK] VERIFIED |
| D23 | `plan:880` — the Δ measurement "runs … with today's project `deep`" | the global `deep` seat exists since 0.9.7 on the same model; the project `deep` retires at P3 | re-base the sentence to "the `deep` seat (global since 0.9.7)"; the measurement is still not run | [PACK] PARTIALLY VERIFIED |
| D24 | (informational) prompt bodies carry pre-existing seat drift | `roster/global-agent/strong-code.md:4` says "(minimax, xhigh)" — the seat is inkling-2-small; `strong-review.md:4` calls strong-code's output "minimax family" — it is inkling; `strong-design-review-alternative.md:13` calls strong-design-alternative "a claude-family rung" — it is qwen, contradicting its own tail | if S1a lands (generated grid) the MODELS.md half dies automatically; the prompt half is a content fix inside the prose stack (step 7) with a reviewed diff | [PACK] VERIFIED |
| D25 | `plan:444-446` — "a name resolves to exactly one file per project; local wins" | **16 of 17** global prompts carry "If the project ships the kit's pipeline agents (`.opencode/agent/`), prefer those — you are the fallback" (verified: `grep -l "you are the fallback" roster/global-agent/*.md \| wc -l` → 16); `README:208` ("Project wins") and `MODELS.md:51-78` tell the same story | after the project retirement the clause is false everywhere → it dies with the retirement (step 9); the two-scope rule is rewritten per `plan:444-446`, which post-retirement only applies to `--local-roster` | [PACK] PARTIALLY VERIFIED (count re-run here: 16/17) |
| D26 | — | the global lock's `kit_version` is `0.9.7` while `VERSION` is `0.10.0`; `--doctor --global` reports an update due. Orphan removal treats "the lock entry" as the only proof of kit origin (`init.sh:1976-1977`), so stale baselines weaken the rollback's proof | run `--update --global` **before** the rename deploys (step 1) so every P3-installed name is lock-proven | [PACK] PARTIALLY VERIFIED (versions confirmed here; doctor output not re-run) |
| **D27 (new)** | — | the 11 project skill copies equal their **0.9.7** install, not HEAD (`git diff v0.9.7 HEAD -- workflow/skill/dev-workflow/SKILL.md` → +7/−1) | "untouched" ≠ "up to date": the wave rewrites 9 copies that were merely stale | [VERIFIED] |
| **D28 (new)** | — | redwood's `CONVENTIONS.md` has **no** `## Project rules` marker → `init.sh:1904-1906` takes the whole-file branch → `update_body_3way` (`:1645-1690`) treats the diverged body as locally customized: **never overwritten**, a `-new` sibling is parked (`:1687-1689`) | re-add the `## Project rules` marker **before** the wave, so the split logic resumes; the project rules are safe in the meantime | [VERIFIED] — code read |
| **D29 (new)** | `init.sh:2116` — the doctor says "tracked file missing (**--update restores it**)" | the update path never creates a missing rules/convention file: `update_rules_conventions` skips a missing destination ("`--update` never creates any of them", `init.sh:1893-1900`); the copy-if-absent templates live only in the **install** path (`init.sh:2481-2518`) | rakiz80's missing `CONVENTIONS.md` must be **copied by hand** from the kit template; the doctor's message is inaccurate for this class — a small defect to report, and a trap for the wave operator | [VERIFIED] — code read |

---

## 3. Deliverable 3 — the installed-project inventory

### 3.1 The global deploy (`~/.config/opencode/`)

| Item | State [VERIFIED 2026-12-09] |
|---|---|
| `agent/*.md` | 17 files, the kit's 17 names |
| siblings | zero `.dev-workflow-kit-new`, zero `-prev` |
| lock | `kit_version "0.9.7"`, `version 1`, `usage_enabled true`, `components ["roster"]`, 17 `agent/*.md` keys, no orphans |
| overrides | **absent** (D20) |
| `skills/` | 11 dirs (cppgraph, masora, hyperframes ×8, media-use) — **no `dev-workflow`, no `scratch-workflow`**; the §3.6 global-skill collision risk is nil today |
| `opencode.jsonc` | inline agents `build`, `explore`, `plan` → an inline `explore` exists → `cheap-explore` is mandatory (D13) |
| usage data | `~/.local/share/dev-workflow-kit/usage/` exists |

### 3.2 The 11 kit-installed projects

Discovery: `dev-workflow.json` + `.opencode/.dev-workflow-kit-lock.json`. All 11 locks sit at
`kit_version 0.9.7`. All 11 have 5 lock-managed project agents, a hook and a skill copy. The kit
template `workflow/templates/dev-workflow.json` is a 12th file but not a project; neither the kit
root nor the bench root has a `dev-workflow.json` or a lock.

| # | Project | Lock keys | `.opencode/agent/` | Root workflow docs | Skill copy | CONVENTIONS kit-part | Extra |
|---|---|---|---|---|---|---|---|
| 1 | `AmstradCPC/Frank` | CONV, 5 agents, hook, skill (8) | 5 kit | TODO INPROGRESS CHANGELOG DESIGNS CONV SPEC dwj | untouched | prefix **equal** | parked `.git/hooks/pre-commit.dev-workflow-kit` (identical to the kit hook; a user hook is active) |
| 2 | `AmstradCPC/Pete` | CONV, RULES, 5 agents, hook, skill (9) | 5 kit | + RULES | untouched | prefix **DIFFERS** | parked `CONVENTIONS.md.dev-workflow-kit-new`; RULES.md on disk |
| 3 | `AmstradCPC/rakiz80` | CONV, 5 agents, hook, skill (8) | 5 kit | no CONV on disk | untouched | **ABSENT** (lock-managed file missing) | `--update` restores it |
| 4 | `Audio/AudioDataFusion` | CONV, RULES, 5 agents, hook, skill (9) | 5 kit | no DESIGNS | **DIVERGED** (matches no tag v0.8.0–v0.9.7; differs from its own lock baseline) | prefix **equal** | parked `SKILL.md.dev-workflow-kit-new` (itself ≠ current kit) |
| 5 | `Audio/AutoHQStemization` | CONV, 5 agents, hook, skill (8) | 5 kit | no DESIGNS | untouched | prefix **equal** | clean |
| 6 | `IA-tooling/Masora` | CONV, 5 agents, hook, skill (8) | 5 kit | no DESIGNS | **DIVERGED** (matches no tag) | prefix **DIFFERS** | parked `SKILL.md.dev-workflow-kit-new` + `CONVENTIONS.md.dev-workflow-kit-new` |
| 7 | `IA-tooling/cppgraph` | CONV, 5 agents, hook, skill (8) | 5 kit + **1 user-owned `precommit-check.md`** (not in the lock) | no DESIGNS | untouched | prefix **equal** | the lock-driven design guarantees the extra agent is never touched (`init.sh:1976-1977`) |
| 8 | `IA-tooling/redwood` | CONV, RULES, 5 agents, hook, skill (9) | 5 kit | no DESIGNS, no SPEC | untouched | **NO MARKER** → whole-file unit → the file is **frozen**, not overwritten (D28) | parked `CONVENTIONS.md.dev-workflow-kit-new` |
| 9 | `RSU_ESPP` | CONV, RULES, 5 agents, hook, skill (9) | 5 kit | full set | untouched | prefix **equal** (whole file byte-identical to the kit template) | clean — the reference project |
| 10 | `javaduck.2025` | CONV, CONVENTIONS.python.md, 5 agents, hook, skill (9); **RULES not lock-managed** | 5 kit | full set incl. RULES.md | untouched | prefix **equal** (CONVENTIONS.md + CONVENTIONS.python.md at the root) | parked `RULES.md.dev-workflow-kit-new` — an **unmanaged** leftover (RULES.md is not lock-managed, so the kit never touches it) → owner merge-or-delete |
| 11 | `rakiz.netfr` | CONV, RULES, 5 agents, hook, skill (9) | 5 kit | full set | untouched | prefix **equal** | clean |

### 3.3 Aggregate facts

- **55 project agent copies, 0 customized** — every one matches its lock baseline
  (`body_sha256`) after stripping the injected lines. Verified here for all 55. The §3.6
  "customized agent → kept, warned" branch has **zero instances**.
- **11 skill copies: 9 untouched, 2 diverged** (AudioDataFusion, Masora). "Untouched" = byte-equal
  to the 0.9.7 body **and** to the lock baseline. The 2 diverged bodies match **no** release tag —
  their origin is unknown; treat them as customized (D-A19 auto-move + warn).
- **CONVENTIONS kit-part: 3 customized** (Pete, Masora — prefix differs; redwood — no marker),
  1 missing (rakiz80), 7 untouched. Not a P3 blocker (conventions stay project-owned in every
  branch of §3.6) but it drives `--update` noise: redwood's marker-less file is frozen (D28, no
  overwrite risk) and rakiz80's missing file is not restored by `--update` (D29, copy by hand).
- **Per-project P3 touch count:** 1 × `init.sh --update` each (orphans the 5 project agents into
  `dev-workflow-kit-backup/<ts>/`, removes or `-prev`s the skill copy per the branch, restores
  rakiz80's CONVENTIONS, refreshes the lock to 1.0.0) + 1 × `--update --global` machine-wide.

---

## 4. Deliverable 4 — the §3.6 decision table, filled

### 4.1 The plan's table (verbatim, `workflow-v2.1.md:454-457`)

| Precedence observed | Untouched project copy | Customized project copy | Global skill install |
|---|---|---|---|
| project wins | removed | moved to `-prev` automatically, warned; owner re-expresses its rules in `CONVENTIONS.md`/`RULES.md` | immediately |
| global wins / undefined | removed | moved to `-prev` automatically, warned | only after every migrated project lost its copy |

The precedence branch is **one global experiment** (OD-7), not a per-project choice. The
"customized" column is decided per project — by the skill copy's state.

**The `-prev` auto-move mechanism does not exist today.** `-prev` is global-mode-only
(`init.sh:1667`, `_overwrite_with_prev` at `:1704-1719`); project-mode updates park a
`.dev-workflow-kit-new` sibling instead. P3 must build the project-skill `-prev` move **before**
the wave, or the "customized" column has nothing to execute (and the rollback's R4 has no
recoverable artifact).

### 4.2 The filled table, per project

Under **branch P** ("project wins") and **branch G** ("global wins / undefined"), the per-project
outcome differs only in **when** the global skill may be installed — never in what happens to the
project copy. Both branches: untouched → removed; customized → `-prev` + warn.

| # | Project | Skill copy | Project agents | Branch P | Branch G | Extra work at migration |
|---|---|---|---|---|---|---|
| 1 | Frank | untouched | 5 untouched | skill removed, agents orphaned → backup + removed | same; global skill only after the wave | re-arm the parked hook (`pre-commit.dev-workflow-kit` → `pre-commit`) |
| 2 | Pete | untouched | 5 untouched | idem | idem | merge the parked `CONVENTIONS.md.dev-workflow-kit-new` (owner) |
| 3 | rakiz80 | untouched | 5 untouched | idem | idem | **`CONVENTIONS.md` must be copied by hand** from the kit template — `--update` never creates a missing rules file (`init.sh:1893-1900`); the doctor's "(--update restores it)" message (`:2116`) is inaccurate for this class (D29) |
| 4 | **AudioDataFusion** | **customized** | 5 untouched | skill → `SKILL.md.dev-workflow-kit-prev` + warning; project rules re-expressed in CONV/RULES | idem | **owner triage**: confirm nothing project-specific lives in that body; triage the stale `-new` sibling |
| 5 | AutoHQStemization | untouched | 5 untouched | plain | plain | — |
| 6 | **Masora** | **customized** | 5 untouched | skill → `-prev` + warning | idem | owner triage + merge the parked CONV sibling |
| 7 | cppgraph | untouched | 5 untouched (+1 user-owned) | plain | plain | **never touch `precommit-check.md`** (not lock-managed) |
| 8 | redwood | untouched | 5 untouched | plain | plain | **marker triage before the wave** (D28): re-add the `## Project rules` marker so the split logic resumes — the project rules are safe meanwhile (never overwritten), but the file is frozen: the kit part never updates again |
| 9 | RSU_ESPP | untouched | 5 untouched | plain | plain | reference project — use it to validate the wave |
| 10 | javaduck.2025 | untouched | 5 untouched | plain | plain | merge-or-delete the unmanaged `RULES.md.dev-workflow-kit-new` |
| 11 | rakiz.netfr | untouched | 5 untouched | plain | plain | — |

**Migration path (the ordered actions per project), identical for all 11:**
1. `init.sh --update <project>` from the 1.0.0 kit → the 5 legacy project agents become orphans
   (lock-proven, kit source gone) → copied to `dev-workflow-kit-backup/<UTC ts>/` then removed
   (`init.sh:2024-2032`), the lock entry archived to `lock-entries.jsonl` (`:1966`).
2. The skill copy: removed (9 projects) or moved to `-prev` with a warning (2 projects).
3. Per-project extras as listed above (rakiz80's `CONVENTIONS.md` copied by hand — D29).
4. `init.sh --doctor <project>` → clean.
5. Only after **all 11** are done: the global skill installs (branch G) and the global roster is
   re-deployed (17 old names → 19 new).

### 4.3 The customization question, settled explicitly

The brief carried "10 of 11 projects differ from the kit baseline (only RSU_ESPP matches)" as a
known refutation of the alt audit's "customized in 3". **Re-measured here, that number answers a
different question:**

- Compared as **whole files** against the kit template: 10 of 11 differ (RSU_ESPP is byte-identical)
  — because 10 projects appended their own `## Project rules` section. This is *expected*, not
  customization.
- Compared with the **kit's own unit** — `_rules_prefix_hash` (`init.sh:1003-1012`); the unit
  table (`init.sh:957-977`) assigns the raw whole-file hash to `CONVENTIONS.md`/`RULES.md` **only
  when they lack the marker** (`:967-969`): **7 projects have an untouched kit-authored prefix;
  2 differ (Pete, Masora); 1 has no marker (redwood); 1 is missing (rakiz80)**.
- **Customized = 3** (Pete, Masora, redwood) — the alt audit's number, and the number that matters
  for the decision table (whose "customized" column is about the **skill copy**, where the count is
  **2**: AudioDataFusion, Masora).

The kit's own unit is the tie-breaker because the kit's `--update` uses it: a project whose kit
prefix matches is not reported as drift by `--doctor`, and one whose prefix differs is. Using the
raw hash would report drift on 10 of 11 projects and drown the real signal in the wave's output.

---

## 5. Deliverable 5 — rollback costing

The plan's rollback text (`plan:865-870`) survives in shape. Its cost is roughly double what the
plan prices, and one of the alt audit's blockers has since cleared.

| Step | Verdict | Cost / evidence |
|---|---|---|
| R1 `git revert` the P3 commits | **VALID, costlier** | The revert must restore `build.sh --check` green across **five** artifact families (`build.sh:257-266` `artifact_pairs`: MODELS.md, LEADERBOARD.html, injected-preview, 5 spliced review prompts) plus the fragment's `global` keys and `order` (D4's die-paths, `build.sh:142-162`) plus build.sh's own `REVIEW_TARGETS` (`:52-58`) plus `scripts/smoke.sh:375-381`. A bench campaign that re-seats models.json between 1.0.0 and the rollback makes the revert conflict → manual reconciliation + a `roster/build.sh` re-run before ANY deploy (the gate refuses otherwise, `init.sh:519-525`). `RULES.md:10` (R4) keeps history forward-only: the v1.0.0 tag stays; the rollback is a revert commit, not a rewrite. **The version consequence (a breaking un-rename) is a PROJECTION, not a fact** — the kit's policy is "breaking → major" judged at delivery (`plan:115-118`: "the version number is decided at DELIVERY, never during development"), so the rollback release's number is decided then, not now. |
| R2 `--update --global`: orphan removal deletes the new names, the old names come back | **VALID — confirmed in code** | `update_orphans` (`init.sh:1984-2034`) removes any lock-proven agent whose kit source vanished (`:2011`), COPYING it to `dev-workflow-kit-backup/<UTC ts>/` first (`:2027-2028`), then prunes the key and archives the entry to `lock-entries.jsonl` (`:1966`). Source-existence-driven → it works without any `renamed` map. **Wording correction:** the backups land in the **backup dir**, not `-prev` (`plan:426-427` is superseded — D3). **Precondition:** the new names must be lock-proven — they will be (the install loop is file-driven, `init.sh:2624-2628`), but only if step 1 (baseline refresh) ran first, so the lock baselines are current. |
| R3 projects: `--update` per project restores from the kit | **VALID — count corrected** | **11** projects (D9), not 9. If the retirement stack is reverted too, `workflow/agent/` returns and each `--update` reinstalls the 5 agents (file-driven, `init.sh:2624-2628`). The removed copies survive in each project's backup dir regardless. Cost: 11 manual runs + 11 report reviews. |
| R4 a customized skill copy is recovered by hand | **VALID — path and mechanism corrected** | The deployed path is `.opencode/skill/dev-workflow/SKILL.md` **singular** (`init.sh:2315`, `:2430`, `:2634`), not the plan's plural `.opencode/skills/`. Affected today: exactly **2** (AudioDataFusion, Masora). **The D-A19 auto-move-to-`-prev` mechanism is UNBUILT** — P3 must build it (step 4) before the rollback can rely on it; recovery stays one `mv` per project. |
| R5 the bench gate | **NOT covered by the plan** | The bench's `check-decoupling.py` token update does not revert with the kit. Harmless direction (extra tokens for names the reverted kit no longer ships only over-block leaks). **Lean: the bench keeps BOTH old and new tokens permanently → no bench rollback is ever needed.** |
| R6 the clean-tree gate | **CLEARED** | `scripts/release.sh:39-40` refuses a dirty tree. The alt audit's staged SKILL.md edit has landed (`2b83613`) and the tree is clean → this blocker is gone. It must simply stay clean through the release. |
| R7 the overrides keys | **not covered by the plan** | If P3 migrates override keys through `renamed` (D20), the revert runs the inverse migration — satisfied by reverting the same code plus one `--update --global`. **Cost today: zero** (no overrides file exists). |

**The point of no return is the rename switch (step 6), and it must be exactly one commit.**
Everything before it is mechanism-only and revertible with zero adopter impact; everything after
it touches adopters and costs the full R1–R4 table to undo.

---

## 6. Sequencing — pre-rename vs atomic

**The rule:** mechanism (name-independent) lands early and small; the **data** edit (the rename)
lands late and **atomically**; the prose lands in the same release but in a separate commit; the
migration (owner-run) lands last.

Atomicity is not a preference here — it is enforced by the code: `check_lb_seats`
(`build.sh:142-162`) dies when the fragment's keys/`order` and the filenames diverge, and
`init.sh --global` refuses to deploy while `build.sh --check` fails (`init.sh:520-524`). A partial
rename cannot be deployed at all. The only freedom is **where the atomic boundary sits**, and the
answer is: on the rename commit itself, with the prose outside it (a prose failure must not cost
a revert of the data).

| Layer | Lands | Why here |
|---|---|---|
| **Mechanism** — schema fields, build.sh generation, the `renamed`/`retired` plumbing, the scan generator, the orphan-message generator, the project-skill `-prev` move, the global-skill install machinery, the pr-review drop, the AUTONOMOUS-RUN split | **before** the rename, in the same release or a 0.10.x release | name-independent → testable with neutral data → the rename becomes a data edit; each is revertible with zero adopter impact |
| **Data** — the 7 key renames + 2 new seats + 7 file moves + the fragment's keys/`order`/`project` + build.sh's `REVIEW_TARGETS` + smoke.sh's paths + regenerated artifacts | **one atomic commit** | enforced by D4/D5's fail-closed gates; the point of no return |
| **Prose** — MODELS.md hand regions, README, LEADERBOARD's hand note, the fragment's `why` narratives, 12 prompt bodies, SKILL.md's project-seat routing | **after the data commit, same release, separate commit** | the rename's diff stays small and reviewable; the prose diff is content, not data |
| **Scan arming** — patterns generated from the maps, scope widened | **after the prose** (same release) | the scan is the gate that *proves* the prose is complete; arming it earlier just fails |
| **Migration** — 11 project updates + the global deploy | **after the release** | adopters are touched last, and only by the owner |

**Why the rename comes before the project retirement.** The tier names have a map (old → new) so
the prose sweep is mechanical; the project seats do not (`deep`'s name survives globally, so its
prose replacements differ per context). Renaming first means one sweep with two substitution
tables; retiring first means two sweeps over the same 12+ files with no map for the ambiguous case.

---

## 7. Owner decisions (one word each)

Each question: the recommendation is in **bold** and can be approved with a single word
("yes"/"no"/the alternative name). Nothing below needs a re-decision later.

| # | Question | Recommended | One-line reason |
|---|---|---|---|
| **OD-1** | The advisor seat keeps the bare name `deep`, or is renamed to `deep-consult`? | **`deep-consult`** | The advisor is off-ladder and is a *consult* by 0.9.7 ruling; a bare `deep` inside the deep tier collides with the `deep-` prefix (`deep-code`, `deep-design`, `deep-review`), and `deep-consult` is already in the bench's `RUNG_TOKENS` so no bench churn is needed. *(Declining keeps `deep` — legal, but the ambiguity stays.)* |
| **OD-2** | Does the vacant design-review deep slot get a pre-named key `deep-design-review` with `vacant: true`, `next: "stop"`? | **yes** | The name is owner-closed (`docs/plans/2026-12-06-deep-design-review-proposal.md:3`), the bench already lists the token, and a key without a file is invisible to the file-driven generator (`build.sh:85-91`) — one data line, zero risk, and the ladder's STOP becomes data instead of prose. |
| **OD-3** | `cheap-mech`'s `next` field: `cheap-code` (sideways) or `stop`? | **`cheap-code`** | The shipped rationale routes ambiguous work sideways to the implementer, not up the ladder; §3.3's schema has no sideways case, so the value carries the redirect and the description states it is not an escalation. |
| **OD-4** | The project `explore` seat becomes the global `cheap-explore`? | **yes** | Forced, not preferred: the owner's `opencode.jsonc` defines an inline `explore` agent, and the cheap tier is where the read-only explore function belongs (`plan:592`). |
| **OD-5** | The new arbiter seat is named `arbiter`? | **yes** | It is the plan's owner-ruled name (`plan:594`) and it sits outside the four tiers (a special seat), so it takes no tier prefix. |
| **OD-6** | The arbiter's model: the ruled `gemini-4-argon` (provisional) or a re-derivation? | **`gemini-4-argon`, marked provisional** | Argon left every roster seat on 2026-12-04 but survives as a reserved `prices` entry; an owner ruling stands until re-ruled, and the consequence must be written down — with no gemini family on the roster, *every* dispute pair is currently admissible, so `plan:213-215`'s example must be rewritten. |
| **OD-7** | Which §3.6 precedence branch? | **global wins / undefined** | The kit never deployed a global skill, so project-vs-global precedence is unproven; the safe branch installs the global skill only after every project copy is gone, and no outcome ships two same-named skills (`plan:459-461`). |
| **OD-8** | The retired-name scan scope | **widen** to `roster/MODELS.md`, `README.md`, `roster/fragments/`, `scripts/smoke.sh`, `roster/build.sh`, `LEADERBOARD.html`'s hand region | Those surfaces carry the old names (39 / 15 / 27 / 2 / 2 / 20 occurrences); the current narrow scan (`init.sh:359-362`) proves nothing about them. The cost is whitelist maintenance, kept in-script (`init.sh:356`). |
| **OD-9** | `deep.md`'s semantics: the shipped 0.9.7 human-authorized consult, or the plan's J1/J3? | **keep the shipped semantics** | Rewriting it back to J1/J3 would undo an owner ruling (0.9.7, `RULES.md:13` R7), and J3 now lives in the `deep-*` terminals; re-label the grid row instead of the file. |
| **OD-10** | The undefined phases C / E / B (`TODO.md:10-13` are labels only) | **owner defines them**; meanwhile: D inside 1.0.0, C and E after 1.0.0, B inside 1.0.0 if it is `--local-roster` | The letters are undefined in both repos; C is rename-independent (templates carry zero rung names — verified), E must run *after* the rename or it runs twice, and B-as-`--local-roster` must land after the rename so local rosters are born with the new names. |

---

## 8. The execution plan for P3

**Gates for every step** (`RULES.md:16` R10 — a task is not done until they pass):
`bash init.sh --self-check` · `bash scripts/smoke.sh` · `bash roster/build.sh --check` · plus the
tests covering the touched area (the kit ships no `tests/` dir — `scripts/` holds `release.sh` and
`smoke.sh` only, so "the tests covering the touched area" means the gate set plus a fixture for
anything new).

**Relay policy** (`SKILL.md`, the apprentice-master relay rule): a step whose cost is a *fat
reading* gets an apprentice (facts, `file:line` citations, inventories, negative results — never
verdicts) and the master judges on the pack. A step whose cost is a *mechanical* sweep gets a
**script**, not an agent. The master (strong rung) never reads the fat sources directly.

| # | Step | Gate | Rollback | Relay |
|---|---|---|---|---|
| **0** | **Owner triage (no code).** redwood's `CONVENTIONS.md` marker (D28 — re-add it); rakiz80's missing `CONVENTIONS.md` (D29 — copy it by hand); javaduck's unmanaged `RULES.md.dev-workflow-kit-new`; the 2 unknown-origin skill bodies (ADF, Masora) — confirm nothing project-specific lives in them | — | n/a | owner; the 11-project state table above is the brief |
| **1** | **Baseline refresh.** `init.sh --update --global` → the global lock moves 0.9.7 → 0.10.0, so every later install is lock-proven and R2's proof holds (D26) | `--doctor --global` clean; `--global` refuses to deploy while `build.sh --check` fails | `--update --global` again (bodies identical — a no-op sync) | — (one command) |
| **2** | **`models.json` restructure under the CURRENT names.** Add `tier`/`function`/`next` to the 17 global seats; add the `renamed`/`retired` maps **with neutral data** (`renamed: {}`, `retired: ["strong-design-review-alternative2"]`); add `tier`/`function` to the 5 project seats *only if* the retirement lands after them — otherwise skip them (C9) | `roster/build.sh --check` + `init.sh --self-check` + `scripts/smoke.sh` | revert the commit (no adopter impact: no name moved) | **apprentice**: per-seat `tier`/`function`/`next` read out of the 17 prompts + the fragment; the master fixes the schema and the values |
| **3** | **`build.sh` generation.** (a) the MODELS.md four-tier grid becomes a **generated** region (from `tier`/`function` + the fragment's bench data) and the hand grid at `MODELS.md:243-250` is deleted; (b) `init.sh` derives `RETIRED_NAME_PATTERNS` from the maps (`init.sh:348-350` already says so); (c) orphan messages consume `renamed`; (d) the overrides-key migration hook (D20) | the same three gates + a fixture proving a **neutral** map changes the scan output not at all | revert (mechanism only; neutral data ⇒ zero adopter impact) | **apprentice**: the field-by-field mapping of the fragment's `stage`/`score`/`cost`/`why` onto the grid columns |
| **4** | **§3.6 migration machinery, written and fixture-tested BEFORE any project is touched.** (a) the D-A19 auto-move-to-`-prev` for a customized project skill copy (today it does not exist — §4.1); (b) the global-skill install machinery (the config dir's `skills/dev-workflow/`, reusing the `skill/…` lock namespace, `init.sh:321`); (c) the `renamed`-aware orphan messaging; (d) the doctor message for a missing rules file (D29) — it promises "--update restores it", which the update path does not do; the fixture must pin the real behaviour (never created, never overwritten) | a **fixture project** in a temp dir exercising: untouched skill / customized skill / customized agent / missing CONVENTIONS / marker-less CONVENTIONS / a user-owned extra agent; plus `scripts/smoke.sh` | revert (nothing is deployed yet) | the 11-project state table in §4.2 **is** the apprentice pack for this step |
| **5** | **Name-independent cleanups** (moved before the rename — see Deviations): drop `--only=pr-review` (D19: parser `init.sh:462-479`, manifest `:421`, self-check `:334-337`, update step `:1911-1913`); split `AUTONOMOUS-RUN.md` per `plan:619-624` and shrink the root allowlist to 5 (`init.sh:378-387`) | `init.sh --self-check` + `scripts/smoke.sh` | revert | — (mechanical) |
| **6** | **THE RENAME SWITCH — one atomic commit.** 7 models.json key renames + `renamed` map filled; 7 `git mv` in `roster/global-agent/`; **add** `cheap-explore.md` (donor `workflow/agent/explore.md`) + its key + fragment entry + `order` slot; fragment `global` keys + `order` renamed; fragment `project` → `{}`; build.sh `REVIEW_TARGETS` (`:52-58`) updated; `scripts/smoke.sh:375-381` paths updated; all artifacts regenerated | `roster/build.sh --check` green (5 artifact families) + `init.sh --self-check` + `scripts/smoke.sh` | **`git revert`** — the point of no return; cost per §5 (R1–R7) | **cheap-code implements**, cheap-review reviews (RULES.md:7 R1); the master owns the atomicity |
| **7** | **Prose rewrite** (same release, after step 6): MODELS.md hand regions (`:51-78` two-scopes, `:346-352` escalation, `:386-396` variants); README (`:65` count → 19+2, `:203` roster list, `:5/:29/:55`, `:208` "Project wins" removal); `LEADERBOARD.html:30/:33`; the fragment's 27 `why` occurrences; 12 prompt bodies (30 occurrences) incl. the ladder lines and the stale-family prose (D24) and the 16× "prefer those — you are the fallback" clause (D25); SKILL.md's project-seat routing (`explore` → `cheap-explore`, the `review` fallback) and the arbiter admissibility sentence; the plan's §2.3 example rewrite | the three gates | revert (separate from step 6 → a prose failure does not cost a data revert) | **script**, not an agent: the occurrence inventory is a grep (`strong-code-alternative2?\|…` over the 6 surfaces) — the relay is for reading, not for counting |
| **8** | **Retired-name scan arming.** Patterns generated from the maps; scope widened per OD-8; the in-script whitelist populated with the legal mentions (CHANGELOG, the `renamed` map itself, `TODO.md:8`, `docs/history/`) | `init.sh --self-check` — **it must now fail on any surviving old name**: the scan is the proof that step 7 is complete | revert (the scan returns to its 2 hardcoded patterns) | — |
| **9** | **The 11-project re-injection** (owner-run, in the §4.2 order): `init.sh --update <project>` ×11, then `--doctor <project>` ×11. The global skill installs **after** the last project (branch G) | `--doctor` clean per project; the 2 customized copies are `-prev` + warned, not lost | per project: restore the 5 agents from `dev-workflow-kit-backup/<ts>/` + `mv` the `-prev` back + `--update` again — 11 manual runs | — |
| **10** | **The global deploy of the renamed roster.** `init.sh --update --global` → the 17 old global names are orphaned into the backup dir and pruned from the lock; the 19 new names install; the global skill installs (branch G) | `--doctor --global` clean; the lock's `kit_version` = 1.0.0 | `--update --global` on the reverted kit (R2) | — |
| **11** | **Bench companion commit** (separate repo, forward-only): add `alt-code`, `alt-design`, `alt-design-review`, `alt-review`, `deep-code`, `deep-design`, `deep-review`, `arbiter`, `cheap-explore` (+ `deep-consult` if OD-1 is approved) to `harness/check-decoupling.py`'s `RUNG_TOKENS`/`VOCAB`; **keep the old tokens** | the bench's own `check-decoupling.py` gate | forward-only by design (R5) — no rollback needed | — (a handful of lines) |
| **12** | **README rewrite + release 1.0.0.** README (counts, roster list, file tree, the two-scope paragraph), `CHANGELOG.md` entry (breaking: the rung rename + the project-seat retirement), `VERSION` → `1.0.0`, tag `v1.0.0` | `scripts/release.sh` clean-tree gate + the three gates + the CHANGELOG entry present | revert the release commits (the tag stays; `RULES.md:10` R4 forbids a rewrite) | — |

### 8.1 Deviations from the brief's step list (and why)

1. **The pr-review drop and the AUTONOMOUS-RUN split move BEFORE the rename** (step 5 instead of
   steps 7-8 in the brief's order). Both are name-independent dead-surface removals; leaving them
   after the rename puts unrelated deletions inside the release that must stay reviewable. This is
   a re-ordering only — both land in 1.0.0.
2. **The retired-name scan is armed after the prose rewrite** (step 8, after step 7). Arming it
   before the prose would simply fail; the scan is the *proof* that the prose is complete, so it
   must be the last kit-side gate before the adopters are touched. It is kit-side, so its position
   relative to the project wave (step 9) does not matter.
3. **A baseline-refresh step is added before the rename** (step 1): the global lock is at 0.9.7, and
   R2's "the new names are lock-proven" proof needs current baselines (D26).
4. **The §3.6 migration machinery is split out of the project wave** (step 4): the brief's
   "written + fixture-tested BEFORE init.sh" is promoted to its own gated step, because the
   customized branch's auto-move does not exist today and the rollback depends on it (R4).
5. **The arbiter does not ride the atomic commit.** `cheap-explore` must (it is the rename
   target of the `explore` seat); the arbiter is additive and may land one commit later in the
   same release — keeping the point-of-no-return commit minimal while OD-6 (its model) is still
   open. If the owner prefers one commit, that is a one-word decision: **yes, ride along**.

---

## 9. Rejected alternatives (with the reason)

| Alternative | Why rejected |
|---|---|
| The alt audit's S1 as written (generate the frontmatter `description` and the ladder line for all 17 prompts) | It requires inserting generated-marker pairs into 17 prompt files — the same file set the rename touches anyway. It moves risk; it does not remove it. Split into S1a (data + the MODELS.md tier grid — lands) and S1b (frontmatter/ladder-line generation — defers to 1.1.0). |
| Rename first, schema after (the alt audit's "A first" alternative) | The atomic commit then also carries a 12-file prose sweep and ~120 old-name occurrences across five surfaces → the point of no return becomes huge and the revert coarse. |
| Rename the roster but not the fragment's `global` keys / `order` | `build.sh:142-162` dies on divergence and `init.sh:520-524` refuses to deploy → undeployable, not merely inconsistent. |
| Retire the project seats BEFORE the tier rename | The project seats have no old→new map (`deep`'s name survives globally), so the prose pass would run twice over the same files with an ambiguous case in the middle. |
| Keep `deep` as the advisor name | Rejected as the *default lean* (the owner's call, OD-1): inside the deep tier a bare `deep` collides with the `deep-` prefix. `deep-consult` also matches the seat's shipped semantics and is already a bench token. |
| Keep the retired-name scan narrow | It would prove nothing: the old names live in files the scan does not read. |
| Ship the arbiter inside the atomic rename commit | Rejected as the default (OD-6 unresolved): it couples a new seat to the point of no return. `cheap-explore` cannot be decoupled — it is a rename target. |
| Roll back the rename with an "un-rename" release instead of `git revert` | `RULES.md:10` (R4) makes history forward-only: no rewrites, no force-push, no interactive rebase. A revert commit is forward-only. |
| Defer `--local-roster` to 1.1.0 | Accepted as the default (it does not exist today, nothing depends on it) — but if it ships inside 1.0.0 it must land **after** the rename, so local rosters are born with the new names and never migrated. |
| Treat the whole plan as still authoritative on the 19-rung composition | The composition closes, but the plan's model annotations, family arithmetic and the `deep.md` (J1/J3) task are history (D11, D15, OD-9). Names only; every model cell is re-read from `roster/models.json` at execution time. |

---

## 10. What I could NOT settle (stated, not assumed)

1. **Project-vs-global skill precedence** (D10) — unproven. The experiment (step 4's fixture plus
   a live check) must run before OD-7's branch is executed. **[UNVERIFIED]**
2. **Whether opencode loads the project SINGULAR `.opencode/skill/` at all** — it is the kit's
   shipped path since pre-0.9 and owners report the skill working, but no direct test was run.
   **[ASSUMPTION — inherited from the kit, not verified here]**
3. **The content of the two diverged skill bodies** (AudioDataFusion, Masora) — they match no
   release tag; I cannot prove they contain nothing the owner wants. Step 0 is the owner's call.
   **[UNVERIFIED — owner triage]**
4. **The phases C / E / B** (`TODO.md:10-13` are labels only, undefined in both repos) — §8's
   post-1.0.0 placement of C and E is a lean, not a fact. **[UNVERIFIED — owner-only]**
5. **redwood's marker-less `CONVENTIONS.md`** — resolved by code read, not by a run: the whole-file
   branch parks a `-new` sibling and never overwrites (`init.sh:1904-1906` → `:1645-1690`). The
   *practical* consequence (the file stays frozen) was not observed on a live `--update`.
   **[PARTIAL — code read]**
6. **The doctor's "tracked file missing (--update restores it)" message** (`init.sh:2116`) vs the
   update path that never creates a missing rules file (`init.sh:1893-1900`) — a defect in the
   message, not in the sync; confirmed by code read, not by a run. **[VERIFIED — code read]**
7. **The rollback's version number** (the alt audit's "2.0.0-class") — a projection over the kit's
   "breaking → major" policy (`plan:115-118` — "the version number is decided at DELIVERY, never
   during development"). **[PROJECTION]**
8. **The full 17/17 deployed-body equality loop** against the kit's HEAD — the pack sampled 3 and
   compared all 17 against the lock baselines (0 diffs); I re-verified the 11 projects' 55 agents
   against their lock baselines and did not re-run the global 17/17 loop. **[PACK + partial local]**
9. **The bench's `deep-consult` token** — the token exists in `check-decoupling.py` but the kit has
   never shipped that name (the only kit hits are in `scratch/`). That it anticipates this seat is
   an interpretation, not a fact. **[VERIFIED fact; interpretation marked]**
10. **The bench tree's own P3 artifacts** — the pack searched the kit for a strong-design artifact
   for P3 (none) and did not search the bench. **[UNVERIFIED]**
11. **`init.sh --doctor` output** was not re-executed in this session; the doctor-derived claims
    here are re-derived from the lock baselines and the file comparisons instead. **[PACK]**

---

## 11. Ordered task list for the implementer

No step below requires re-deciding the design. Steps 2-8 are kit-side and leave every adopter
untouched; step 9-10 are owner-run against the adopters; step 12 is the release.

1. **Ask the owner for the ten one-word decisions in §7** (OD-1 … OD-10). Nothing else can start
   without OD-1 (the advisor's name), OD-6 (the arbiter's model) and OD-7 (the skill branch).
2. **Step 0** — owner triage: redwood's missing marker (D28), rakiz80's missing `CONVENTIONS.md`
   (D29), javaduck's orphan sibling, ADF + Masora's skill bodies.
3. **Step 1** — `init.sh --update --global`; `--doctor --global` clean.
4. **Step 2** — `roster/models.json`: `tier`/`function`/`next` on the 17 global seats; `renamed: {}`
   + `retired: ["strong-design-review-alternative2"]`; gates green.
5. **Step 3** — `roster/build.sh`: generate the MODELS.md four-tier grid (delete the hand grid at
   `MODELS.md:243-250`); `init.sh`: derive `RETIRED_NAME_PATTERNS` from the maps; orphan messages
   consume `renamed`; overrides-key migration hook; gates green + the neutral-map fixture.
6. **Step 4** — `init.sh`: build the project-skill `-prev` auto-move (D-A19), the global-skill
   install machinery, and the marker-less-`CONVENTIONS.md` guard; write the fixture project
   (untouched / customized skill / customized agent / missing CONV / marker-less CONV / user-owned
   extra agent) and run it.
7. **Step 5** — drop `--only=pr-review`; split `AUTONOMOUS-RUN.md`; shrink the root allowlist;
   gates green.
8. **Step 6** — **the atomic rename commit**: 7 keys + 7 file moves + `cheap-explore` (file, key,
   fragment entry, `order` slot) + fragment `global`/`order` renames + fragment `project` → `{}` +
   `build.sh:52-58` + `scripts/smoke.sh:375-381` + regenerate every artifact; three gates green.
9. **Step 7** — the prose sweep (MODELS.md, README, LEADERBOARD.html, the fragment's `why`
   narratives, 12 prompt bodies, SKILL.md's project-seat routing, the plan's §2.3 example);
   review the diff by grep-count, not by reading 985 lines.
10. **Step 8** — arm the widened retired-name scan; `init.sh --self-check` must now prove the
    prose is complete.
11. **Step 9** — the owner runs the 11 project updates in the §4.2 order, `--doctor` per project.
12. **Step 10** — the owner runs `--update --global`; `--doctor --global` clean; the global skill
    installs (branch G).
13. **Step 11** — the bench companion commit (new tokens added, old tokens kept).
14. **Step 12** — the README rewrite, the `CHANGELOG.md` breaking entry, `VERSION` → 1.0.0, the
    `v1.0.0` tag; `scripts/release.sh` clean-tree + the three gates.

**Do not** re-seat any model (D15: a seat change rides the eval track, never the rename) — the only
model write in this release is the arbiter's ruled `gemini-4-argon` (OD-6) — and do not touch the 11
project locks outside steps 9-10.
