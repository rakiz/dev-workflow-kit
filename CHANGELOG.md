# Changelog

All notable changes to this project are documented here.
Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added
- `--global` installs `PREAUTH.md` to `${CONFIG}/PREAUTH.md` (copy-if-absent, never overwritten — owner-managed after first install); `--doctor` reports its state.

## [1.0.0] - 2026-12-09

**Breaking release.** The session roster moves to four tiers — `cheap` / `strong` / `alt` / `deep` — plus the `arbiter` special seat, and the kit is global-first: the agents install into the user-level opencode config with `--global`, not into each project. **The old agent names 404 — re-injection is required per project with `init.sh --update --migrate`** (and `--update --global --migrate` for the session roster). The full old→new table is the `renamed` map in [roster/models.json](roster/models.json), kept there as the single source rather than duplicated here; `retired` in the same file names the names that are gone outright.

### Added
- The apprentice-master relay rule in `SKILL.md` §1: a context-heavy judgment task runs through an evidence pack — the cheap rung carries the fat reading into facts, `file:line` citations, raw inventories, the search map and negative results (never verdicts), the matching strong rung judges on the pack, and the master never reads the fat sources directly; three shapes via `/apprentice` (rough, loop, check), with the pack as the resumable checkpoint.
- The `/apprentice` command (`command/apprentice.md`): a core, lock-tracked prompt command installed in both global and project modes, synced by `init.sh --update`, covered by `--doctor`, and independent of the opt-in usage component — no `/dwk` coupling.
- Four workflow clauses: the implementation-brief acceptance line (checks that prove the outcome, ledger check as floor, answered one by one); the trivial-change exemption (minimal step and design-step artifact, implementation still delegated); portability (state resumable from files alone — `INPROGRESS.md`, checkpoint, ledger); and memory scopes (durable decisions in `DESIGNS.md`, per-task state in `INPROGRESS.md` and the ledger, live artifacts never copied wholesale into long-term notes).
- `docs/plans/2026-12-09-p3-rebase-audit-alt.md`: the P3 re-base audit — renamed-map draft, decision table and 11-project install inventory, with machine-specific paths scrubbed.
- The scratch-workflow skill source (`workflow/skill/scratch-workflow/SKILL.md`): the autonomous-run brief/loop/retro contract, the substitution clause and rules R1–R3 (C3 promoted to an explicit R3), split out of the former root `AUTONOMOUS-RUN.md`. Its path and lock-key shape are asserted by `--self-check` and the lock-key table in smoke; the install wiring lands at the global-deploy step (audit D14).
- The standing pre-authorizations template (`roster/templates/PREAUTH.md`) for `${CONFIG}/PREAUTH.md`: what a run may do without asking, with push explicitly never pre-authorized (V2 D2). Install wiring likewise lands at the global-deploy step. (wired post-tag: `--global` installs it copy-if-absent, owner-managed after first install — see [Unreleased])
- Opt-in `--migrate` (an `--update` modifier, previewed read-only by `--check`): the five-state migration machine — untouched → regenerate, customized → shadow (wins, flagged by `--doctor`, excluded from auto-sync), convergent → adopt, missing → orphan (back up, prune, never silently recreate), new → install — with ambiguous states reported and skipped, fail-closed. Fixture-tested with 66 assertions across 13 sections before any real config was touched.
- `arbiter` (gemini-4-argon, provisional until the next catchup campaign; rules on a contested major only when its family differs from both producer and reviewer), `cheap-explore` (read-only localization at the cheapest acceptable model) and `deep-consult` (human-authorized bounded advisor, off the escalation ladder) join the roster; the first is a new special seat and the last two are renamed seats, not new roles.
- `init.sh --self-check` now arms the retired-name scan: its forbidden patterns are derived from the `retired` list and the old side of every `renamed` entry in `roster/models.json` (13 tokens — five short generic names matched only in agent context, eight hyphen-safe whole-token names), fail-closed on unreadable maps. Historical surfaces (CHANGELOG, `docs/`, the maps themselves) and `init.sh` are exempt by file list; README and the other shipped surfaces are in scope. Tamper-tested (13 planted tokens → exit 1), with false-positive probes exit 0.

### Changed
- The 19-rung roster is now four tiers (`cheap` / `strong` / `alt` / `deep`) plus the `arbiter` special seat. Nine seats were renamed through the `renamed` map (see [roster/models.json](roster/models.json) for the exact old→new table), nine kept their names and `arbiter` is new; `deep-design-review` remains a vacant key with no agent file — the design-review ladder stops there. `roster/build.sh` generates the four-tier MODELS.md grid from new `tier` / `function` / `next` fields; the generated region and `injected-preview.md` are drift-checked and `--global` refuses to deploy on drift.
- Install is global-first: `./init.sh --global` installs the session roster into `${OPENCODE_CONFIG_DIR:-$HOME/.config/opencode}/agent/` and is available in every session; project mode installs only the workflow skill, the hook and the templates. The per-project agent copy model is retired — the five legacy project agents and `workflow/agent/` are gone, and the old agent names 404.
- `AUTONOMOUS-RUN.md` is no longer a tracked root doc: its contract moved to the scratch-workflow skill, its standing pre-authorizations to the PREAUTH template, and the owner journal and anti-patterns to the gitignored `scratch/AUTONOMOUS-RUN-journal.md`. The root-doc allowlist shrinks to the five tracked root docs (README, CHANGELOG, RULES, TODO, INPROGRESS).
- README rewritten for the new shape: 19 rungs with their new names, the global roster and its install/migration path, and an updated doc map that names the skill, the PREAUTH template and the owner journal.
- The public bench carries the companion gate update: its decoupling gate bans the new consumer names as well as the old ones, and its chart sanitizer drops a frozen CSV note that still carried a new name, so a regeneration cannot reintroduce it.
- VERSION 0.10.0 → 1.0.0.

### Removed
- The dead `pr-review` component: the `--only=pr-review` flag and its roughly twenty installer, help, manifest, self-check and update sites. The skill directory itself was already absent (audit D19).
- Four project-mode agent files (`workflow/agent/impl.md`, `review.md`, `design-review.md`, `deep.md`); the fifth project key, `explore`, was renamed into the global `cheap-explore`. All five project keys leave the top-level map (plan C2).

## [0.10.0] - 2026-12-08

Entry date is the release date; the closing work below ran through 2026-12-09.

### Changed
- The repo is split in two: the entire eval corpus (campaigns, harness, methodology, fixtures), scrubbed of machine-specific data, now lives in the public `ai-model-bench` repository with a fresh, forward-only history; the corpus was pruned per its own folding method — folded/superseded artifacts were retired to that repo's git history, not carried forward. The kit is workflow-only.
- The kit keeps a single consumer page, root `LEADERBOARD.html`: the seat table with per-seat rationale (snapshot-dated, regenerated by `roster/build.sh` from `models.json` + fragments) and a link to the bench leaderboard. The old `evals/LEADERBOARD.html` redirect stub is gone; the old URL 404s.
- `EVALS.md` is deleted (its content is the bench's `EVALS-AGGREGATE.md`); the `init.sh` root-doc allowlist is updated. Bench-relevant sections of the frozen planning docs moved to the bench's `docs/HISTORY/` archive, the full originals preserved in this repo's git history.
- VERSION 0.9.7 → 0.10.0. `ai-model-bench:<path>` in older entries = that repository's eval corpus.
- The kit's own minimal development frame landed in `e69313a`: root `RULES.md`, `TODO.md` and `INPROGRESS.md` (this repo's own, not the shipped templates), the README doc-map line and the `init.sh --self-check` root-doc allowlist (README, CHANGELOG, AUTONOMOUS-RUN, RULES, TODO, INPROGRESS). No workflow installs into the kit itself — no lock file, hook or `dev-workflow.json` at the kit root.
- `.gitignore` now ignores the machine-specific `opencode.jsonc` (so `scripts/release.sh`'s clean-tree check passes) and broadens `evals/*.poller.hb` to `*.poller.hb` for stale eval heartbeats anywhere in the tree.
- `roster/MODELS.md` per-role narratives were refreshed to the deployed seats (`695c69d`), including the corrected seat-table cells: `strong-review-alternative` is qwen4-max @high (not the provider-retired 1017) and `strong-code-alternative` haiku @high costs ~$0.15/task.

## [0.9.7] - 2026-12-06

### Added
- Three workflow rules transcribed from the 0.9.7 selection in `SKILL.md` (dense prose, no new rungs): anti-silent-defeat (§1, "The human is right by default") — a request reverting, replacing or invalidating recently accepted work is a conflict shown as what/when/cost, with confirm/clarify/reformulate as the only outcomes, and a subagent variant where a brief contradicting just-written work is raised, not executed; scripted volume (§1 "Implementation briefs are execution-first" + §7 "Verification bound") — predictable serial operations run as a loop with per-case status and a summary file the context reads, an exit 0 without per-case proof is not proof, exploration/unpredictable failures/small N are the bounds; companion-first reading order (§2) — read an existing `.md` companion before the code (the code verifies, the companion orients), conditional on existence, bounded by §7 and the brief's file scope, with §3 verification of its claims and the trivial-file cost boundary; the §1 deep-gate now records the human's explicit per-occurrence authorization of any deep-tier spend, asked as early as decidable (owner ruling 2026-12-06) (backlog 2026-11-30 + 2026-12-04 entries; impl.md/review.md carry the one-clause secondary insertions).
- Two deep-spend proposals written to `docs/plans/` (2026-12-06-deep-design-review-proposal.md, 2026-12-06-deep-prevalidation-proposal.md): an additive post-review deep design-review rung and bounded deep pre-validation/J1 method authoring with a 3-task pilot. Both were proposals to the human; the owner adopted the deep design-review direction and approved the 3-task pilot on 2026-12-06 — the mechanism proposes itself at the trigger moment and never activates alone, no rung, roster or plan change is made without the human's decision, and deep (opus) is never spent unattended: the ask is batched as early as the criteria are decidable (design step when possible) and every occurrence runs only on the human's explicit per-occurrence authorization; the rung keeps the name `deep-design-review` (name decision closed: owner indifferent, 2026-12-06).
- Documented limitation of the 0.9.6 hard-cap breaker: its `session.abort` latch is single-shot with no retry, so a failed abort leaves the child running (marked, not stopped, traced in `usage/errors.log`) and its return is suspect like any breaker cut (§7); the retry remains a possible follow-up, no plugin code changed.
- The deep consult rung is promoted to the global roster (`roster/global-agent/deep.md`, `claude-opus-5.5`, family `claude` — the plan v2.1 "promote to the roster" step): one bounded pass on a prepared execution-first brief, read-only, $4 cap unless the brief states otherwise. The owner ruling of 2026-12-06 lands with it in the skill (§1 deep-gate): every deep-tier spend records the human's explicit request and per-occurrence authorization, asked as early as the trigger is decidable — and deep is off the escalation ladder everywhere: the review prompts (the project one and the four global review rungs, via the shared checklist fragment) route majors along the standard cheap → strong → alternative ladder per §6, and when the ladder is exhausted the orchestrator asks the human before any deep consult (MODELS.md's deep section and README reworded to the same semantics).

## [0.9.6] - 2026-12-05

### Changed
- Roster overhaul from the 2026-12-04 eval campaign (115 runs, 17 models × 5 benches, ~$14;
  panel-scored per `ai-model-bench:2026-12-04/SCORER-SPEC.md`, medians on divergent cells; full grid and
  before/after in `ai-model-bench:2026-12-04/ROSTER-PROPOSAL.md`): deepseek is gone (`fw-deepseek-v4.1-flash`
  and `deepseek-v4p1-flash-1017` retired by the provider) and haiku leaves the volume-impl seat
  (its measured production price is $0.078/MTok blended — x8 its advertised rate, 95% of the bill
  past the 100K cliff). New seats: hy4-flash on explore/cheap-mech/cheap-code/small_model and
  cheap-design-review (DR2 9); ultramarine-1 on cheap-review (IR 4.25, 3/3 defects, $0.014);
  inkling-2-small on strong-code (I2-RG4 13, the bench record — replaces minimax's measured
  2.0 collapse) and strong-design-review-alternative (DR2 8.5); muse-spark-open @max on
  strong-design-review (DR2 10/10) ; qwen4-max @high on strong-review-alternative (IR 4.0,
  O 8/8) ; minimax @max on strong-design (D 8.5 — the progressive primary) with qwen3p8-max
  @high as its escalation (D 8.0-9.25, the only fully-executed-proof design of the campaign).
  Unchanged: sonnet (strong-review, IR 4.75), haiku @medium (cheap-design, D 8.08), opus (deep).
  Family rules hold on both axes (no same-family escalation, no same-family review; the one
  collision — minimax producing and reviewing designs — is resolved by moving both design-review
  seats). Deployed: kit artifacts regenerated (`roster/build.sh --check` OK), 16 global agents
  re-injected, and `init.sh --update` run on all 11 kit-installed projects (explore.md was the
  only deepseek-dependent file in each). Prices for the 10 new models filled from models.dev
  (2026-12-04). Shelf: nemotron x2 (provider down, 3 attempts), grok-4.7 (full-pipeline
  generalist, no seat it dominates), fable/astra/carbon (budget). Known follow-ups: hy4/inkling
  production price curves to be measured by the context-profile pipeline; I2-RG4 gate-1 saturated
  (13 > 11) — re-freeze at the next campaign.

### Added
- Child-context hard-cap breaker: `usage.child_context_hard_cap` (default `200000` tokens) makes the recorder abort a child session once past it (`session.abort`, called once); the soft cap `child_context_cap` (default `100000`) stays the target; a hard cap below the soft cap clamps to the soft cap (note in `usage/errors.log`). Messages from the trip on carry the `ctx_breaker` = `1` record field (the abort's own errored message is not recorded), and `dwk stats --context` gains a `break` column. The aborted dispatch returns an error (`MessageAbortedError`) or a normal answer if the trip landed on its last message; suspect either way. Recovery: checkpoint file only, no resume-for-facts; the re-dispatch must be narrower (SKILL.md §7, Empty report; README usage). Never applies to the orchestrator's own session.
- Leaderboard gains a context-pricing chart (per-model implied $/MTok by context size, production
  telemetry, from recorded requests, not invoices; admitted-alias and excluded models footnoted;
  haiku's 100K price step confirmed at x5.0; routing policy stated as our rule). The usage-distribution
  observations live in EVALS-AGGREGATE.md, not the leaderboard. `verify-charts.py` regenerates the section from the
  TSV, pins golden medians, and fails if a usage statistic appears in the section.

## [0.9.5] - 2026-11-28

### Changed
- Checkpoint stop (the "~15 tool calls without a write / without a conclusion" rule in the seven
  implementer and deep prompts): the worker writes its settled partial state to
  `${TMPDIR:-/tmp}/dwk-checkpoints/<project-dir-name>-<task-slug>-<attempt-id>.md` before
  returning the report, so the state survives a dead session; the name is unique per project,
  task and attempt id, the first line is a marker
  `attempt <attempt-id> | <task-slug> | <project-dir-name>` checked against the ledger line, the
  directory is mode 0700 and the file mode 0600, written through a fresh temp file moved into
  place (a pre-existing non-regular target is refused, and the plain report is returned
  instead). Dev-workflow §7 recovery reads that file first when the return names it or never
  arrived, and derives the path from the ledger line's attempt id and task/step field; a failed
  checkpoint write still returns the factual report.

## [0.9.4] - 2026-11-28

### Changed
- Dev-workflow skill and review prompts: review briefs bound re-verification — each claimed
  total is re-run once against the commit with output redirected to a file, reading stays in
  the diff scope, extra checks need a stated suspicion, and the hook owns the full gate run.
  A return from a session flagged compacted or over the context cap is suspect: its verdict
  is not accepted, and it is re-dispatched fresh with a narrower brief, never resumed. The
  reviewer checklist fragment carries the same bound into the five spliced review rungs.
- Orchestrator compaction: `/compact` is suggested only at a closed boundary (a wave or phase
  committed, or a different subject starting), never with a dispatch in flight, an unpersisted
  return or a fix round open; the configured dispatch threshold (dev-workflow.json, usage
  section) moves the compact forward to the next closed boundary. The orchestrator cap uses
  decidable signals (committed wave or phase, the ledger's dispatch count), not token counts,
  and any compaction, yours or the harness's, is treated as a resume: re-read the ledger,
  reconcile against git, confirm open attempts before the next dispatch.
- Dev-workflow skill and INPROGRESS template: every subagent return is persisted when it
  arrives, and the ledger holds a digest (attempt-id echo, status, file list, numbers with
  their artifact path, finding ids with `file:line`), not the verbatim return; the `task_id`
  stays in its own pipe field.
- Long command outputs land in a file referenced by path (the reviewer fragment and the §1
  execution-first brief); context reads the tail or a grep, never the full output.
- Usage recorder: a `usage` section in `dev-workflow.json` (`child_context_cap` default
  100000, `dispatch_threshold` default 10); the plugin records per-child peak context,
  compactions (host `session.compacted` event, or a context drop: previous context above the
  cap and new under half of the previous, same session, never double-counted with the event)
  and cap crossings;
  `dwk stats --context` (also `/dwk --context`) reports them with the dispatch-threshold
  note; `dwk/usage-selftest.mjs` covers them and runs in `scripts/smoke.sh`.
- Evidence: one fresh review dispatch filled a 1M window to 98% through unbounded
  re-verification and was silently auto-compacted mid-mission; its return did not mention it
  (adopter-reported, 2026-11-28; archived in `docs/history/2026-11-28-orchestrator-context/`).

## [0.9.3] - 2026-11-28

### Changed
- Dev-workflow skill: implementation briefs are execution-first (§1) — settled facts are
  inlined, open verification moves to the design step or a verify-only dispatch, writes
  are ordered and verified by execution, and rescue briefs shrink instead of growing. The
  §7 empty-return rule becomes a recovery table: worktree inspection, at most one
  resume-for-facts, a verified design rerouted down the ladder to the standard implementer
  (lane guards kept: rigorous review budget, reviewer family distinct from the new
  producer), otherwise escalation; the same brief shape is never re-dispatched unchanged.
- Agent prompts gain the attempt-id prefix (`attempt <id>:`), a never-empty-final-message
  rule, and a checkpoint stop after about 15 tool calls without a write: implementers
  `impl`, `cheap-code`, `cheap-mech`, `strong-code`, `strong-code-alternative` and
  `strong-code-alternative2`; consult rung `deep` (checkpoint without a conclusion, no
  write). The four global code rungs (cheap-code, strong-code and both alternatives) also
  stop re-deriving brief-settled facts: reading is narrowed to the files the brief names,
  and proof of the change comes after the write.
- Evidence: 5 dead sessions (completed, empty payload, zero writes) before the change vs
  6/6 healthy dispatches after it (adopter-reported, 2026-11-28; archived in
  `docs/history/2026-11-28-empty-returns/`). Open question: the evidence does not separate
  brief shape from reasoning effort (`variant`) as the exhaustion mechanism; the
  distinguishing experiment is a same-brief re-run at a lower variant, with telemetry
  (tool-call count and reasoning tokens per turn).

## [0.9.2] - 2026-11-28

### Changed
- Agent permission denies widened: `git -C . push` and `git  push` (double space) are
  now caught too, and the read-only rungs (explore, review, design-review) state
  explicitly that bash must not write.
- `/dwk` rejects arguments outside its accepted forms instead of passing them raw to
  the shell.
- The 16 global roster rungs get the same widened `*git*push*` deny as the project
  agents; the seven read-only rungs also state explicitly that bash must not write.

### Fixed
- `--update` now upgrades a kit-installed pre-commit hook: the lock records a
  `hook/pre-commit` baseline and `--update` overwrites a kit-version hook (legacy
  installs detected via the kit's git history). A user-authored hook is still kept, with
  the kit hook parked as an inactive sibling.
- Symlinked directories are refused fail-closed with a warning across every lock-derived
  and usage install path (a committed symlinked dir inside a cloned repo could redirect
  writes or removals outside the project); orphan keys are pruned, and the git hooks path
  (incl. `core.hooksPath`) is guarded too.
- A symlinked `.opencode` in the target project now makes install/`--update` refuse with
  a non-zero exit instead of half-installing and writing the lock outside the project.
- The pre-commit hook no longer silently skips a check entry with an unknown `builtin`
  name or fails open on non-object entries — both now block the commit (fail-closed,
  matching the hook's stated contract).
- The pre-commit hook's CHANGELOG exemption now matches only the configured root
  changelog path, not any `*/CHANGELOG.md` in the tree.
- `/dwk` runs the installed stats script instead of the kit checkout (the installed copy
  was dead, so moving the checkout broke `/dwk`); the models.json path is baked in at
  install via a new `--models` flag, and the sed substitution behind it escapes `|`, `&`
  and `\`.
- `/dwk --project` no longer matches sibling directories by string prefix.
- `/dwk live` renders once and exits on a non-TTY instead of hanging non-interactive
  callers (an agent's shell tool waited for a forever-interval).
- The usage recorder plugin persists (capped) message ids across restarts, so a restart
  can no longer double-count replayed events.

## [0.9.1] - 2026-11-27

### Added
- The human is right by default (skill §1): what the human states about their intent,
  project, layout or history is the working premise — act on it first, never silently
  override it; acting against one requires proof and a concrete example plus their
  confirmation; on a human-vs-artifact collision, show it and ask (the artifact may be
  the stale side).
- Wave lanes and budget (dev-workflow skill §1): each wave is tagged `fast`/`rigorous`
  at the design step — mechanical/standard ⇒ fast unless the wave introduces a contract,
  measured numbers or fail-closed gates ⇒ rigorous; rigorous core units route to the
  strong implementation rung at design time (explicit exception to after-failure
  escalation; an architectural task still passes its design gate); per-wave dispatch
  budget (fast = impl + 1 review; rigorous = impl + review + fix + delta re-review)
  with a hard stop past +2 dispatches; after the §7 recovery check, one stalled return
  on a rigorous unit escalates the rung — scope-halving is not a substitute.
- Wave sizing (skill §1): a wave spans at most about two unrelated deliverables —
  beyond that, split into separate waves with separate commit proposals.
- One home per number (skill §3 baseline): a measured or derived result value lives in
  the artifact that produced it; other documents reference it by path/name and never
  restate it as current truth (dated snapshots with reference allowed in CHANGELOG and
  commit messages; a project `workflow.rules` restatement convention wins; otherwise
  restatements only in DESIGNS.md history).
- Review agents (`review`, `cheap-review`): a number restated outside its home artifact
  is a minor finding — replace the copy by a reference, not a re-sync.
- INPROGRESS template: a wave opens its ledger with a
  `wave <n> | lane fast|rigorous | budget <k> dispatches` header line.

Evidence: a real 12-dispatch wave (5 deliverables under one review, 2 pure stalls cured
by scope-halving instead of rung escalation, 5 of 9 major findings stale or duplicated
numbers, +3,187 lines) replays at ~5 dispatches under these rules at equal quality (owner-reported, 2026-11-27 retro).

## [0.9.0] - 2026-11-27

### Security
- Lock-key sanitization (`f768f7b`): every lock key is classified before any path is
  built from it. Keys containing `..`, a leading `/`, a newline, or any shape outside
  `agent/<name>.md`, `skill/...`, `CONVENTIONS*.md` and `RULES*.md` are pruned from the
  lock with no file touched. A traversal key can no longer delete or overwrite a file
  outside the managed directory.
- Lock keys are iterated NUL-separated (`c78794b`), so a key containing a newline is
  read whole and cannot dodge pruning.

### Added
- Budget and decision log in the INPROGRESS template: a budget line (cap, per-child and max-children, placeholders until the owner rules) with a running spent line, and a decision log with the shapes of the deep-gate and arbitration entries.
- Delegation ledger dispatch lines carry the child session id as task_id=, so the usage recorder can join per-task cost.
- Self-check fails on a retired name in shipped text (skill, templates, agent prompts, global roster prompts, pre-commit hook), with a whitelist for legal mentions (empty today).
- Self-check fails on any root-level markdown file outside README, CHANGELOG, EVALS and (until the next phase) AUTONOMOUS-RUN.
- README doc map: a table of who each documentation file is for and whether it is tracked in git.
- README permission rails state the push rule: one authorization covers exactly one push.
- `init.sh --doctor` (`819cc32`): read-only drift report for `--global` or a target.
  Exit 0 clean, 1 drift, 2 precondition failed. It checks baselines, body vs kit,
  model/variant/family vs the effective value, pending `-new`/`-prev` siblings, orphan
  and out-of-pattern keys, and (`--global`) the roster generator and the usage files.
- Overrides file `dev-workflow-kit.overrides.json` (`1a7f268`): personal model/variant
  choices per agent, applied over `models.json`.
- Orphan removal with backups (`1a7f268`): a lock-proven agent the kit no longer ships
  is copied to `dev-workflow-kit-backup/<UTC timestamp>/`, then removed. Its lock entry
  is kept in `lock-entries.jsonl` (reported as "not archived" when no backup dir exists).
- Global `-prev` overwrite (`c78794b`): with `--update --global`, a diverged roster body
  is overwritten by the kit; the previous file is kept once as `<file>.dev-workflow-kit-prev`.
- Stale sibling cleanup (`c78794b`, `334b848`): a `.dev-workflow-kit-new` whose body
  equals the kit again is removed and reported.
- Roster generator (`c78794b`, `334b848`): `roster/build.sh` writes the MODELS.md
  generated region and `roster/injected-preview.md` from `models.json`. `--check` exits 1
  on drift. Markers must appear exactly once, else it refuses.
- Fail-closed deploy gate (`c78794b`): `init.sh --global` (install and `--update`)
  refuses while `roster/build.sh --check` fails, and names the fix.
- Self-check manifest (`c0812f8`, `c78794b`): lock key shapes are listed in
  `LOCK_KEY_MANIFEST`, and every key the kit tree derives is asserted to be a strict path.
  The roster check runs too.
- Usage recorder and `/dwk` (`6275774`), opt-in for `--global`: `plugin/dwk-usage.js`
  (append-only JSONL under `~/.local/share/dev-workflow-kit/usage/`, one record per
  completed assistant message and per session), `command/dwk.md`, `dwk/stats.mjs`
  (`today|week|month|range`, `--project`, `--by`, `live`, `--prune` at 13 months).
  Install asks on a TTY (default yes); `--no-usage` skips it; the choice is recorded
  in the lock (`usage_enabled`). `--update --global --no-usage` removes the files.
- `models.json` `prices` section (`6275774`): reserved for the usage recorder. All eight
  rates are **null** (unsourced); until a catchup fills them, costs print as `$?`.
- `scripts/smoke.sh` (`778be3f`, `334b848`, `6275774`): sandbox end-to-end gate (global
  and project install, update twice, doctor, zero stray siblings or backups), the
  `_lock_key_kind` table with newline keys, the R1 scenarios, and the usage component.
- `scripts/release.sh` (`778be3f`, `334b848`): runs `--self-check`, `build.sh --check`
  and smoke, and prints the release steps. It writes no release files and never pushes.
- Usage recorder stores `start_ts` (message start) next to `ts` (completion); `dwk stats` shows a `tok/s` column per group, and `--by task` attributes messages through the project ledger's `task_id=` lines.

### Changed
- Reviewer checklist single-sourced: `roster/fragments/review-checklist.md` is spliced into the review rung prompts between generated markers by `roster/build.sh` (checked by `--check`).
- Net effect of the checklist single-sourcing: the five code-review rungs (review, cheap-review, strong-review, and the two strong-review alternatives) share one checklist (the union of their common lenses), and it is inlined as a generated region that `--check` enforces. The two strong-review alternatives keep their rung-specific design-tradeoffs lens outside the shared region. The three design-review rungs keep their own rung-specific lenses by design: each is a different lens with no shared contract to single-source.
- Dev-workflow skill rewritten to the v2.1 text, condensed to about 95 lines. It adds the rule that nothing is true without proof, the commit and push authorization profile, a bound of two review rounds (a fresh second round, no third; an agreed major moves to the next implementer rung, a contested one goes to arbitration or to the user), escalation only on demonstrated failure, resume-or-fresh by phase, a context cap of about 100K tokens per agent session, and status questions answered with status only. The periodic review is condensed to a proposal-only retro with at most two changes.
- File formats moved out of the skill into the template headers: TODO is the roadmap only, CHANGELOG carries the net-change, undo, revert and versioning rules (VERSION and tag decided together at release), DESIGNS is a non-normative archive, and the companion format and enforcement scope are in the README.
- Coding conventions: the three baseline rules are an always-apply block at the top of the CONVENTIONS template; the skill points at it.
- Pre-commit hook header is the single statement of the builtin names and their semantics. The shipped template enables only the companion builtin.
- Shipped dev-workflow.json template: the companion check is labelled companion_md_exists (was companions_exist). New installs only; an existing config is never touched.
- Hand-set `model:`/`variant:` lines migrate (`1a7f268`). The first `--update` moves a
  hand-set value into the overrides file, reports it under "Migrated", and the overrides
  file wins over `models.json`. The former "kept as-is" behaviour no longer exists.
  A value equal to the kit default is never pinned. When the kit default has no variant,
  migrating the model removes the `variant:` line.
- Variant override rule (`1a7f268`): a variant override applies only with its model. When
  the override names a different model, the kit's variant does not carry over.
- Bootstrap verdict (`c78794b`): a diverged body with no lock baseline is reported as
  "diverged, origin unknown", never as "customized", with a `diff` size against the kit.
- Body equal to the kit with a stale lock baseline counts as current, and the baseline is
  refreshed (`c78794b`).
- The family-unknown warning fires once per (file, model) per run (`334b848`). A missing
  `model:` line is no longer reported as an unknown family.
- Planning and docs (`89012b1`): README "Updating" and the `init.sh` header describe the
  shipped behaviour, including the `--doctor` exit codes.
- Cleanup: deployed roster reconciled with the kit. The 17 parked
  `*.dev-workflow-kit-new` siblings and the vacated `strong-design-review-alternative2`
  rung (stale `grok-4.7` mapping) are removed from `~/.config/opencode/agent/`.
  Verification before deletion: 17/17 roster bodies identical (model/variant/family
  lines stripped) (owner-reported; per-file hashes not recorded — not re-auditable, see
  docs/history/2026-11-26-p0-deletion-evidence.md).
- Hygiene: `docs/` is tracked (`plans/`, `history/`); `scratch/` is gitignored for
  owner-private material. Archived `docs/history/2026-11-23-improvement-plan.md` and
  `docs/history/2026-11-25-workflow-v2-proposal.md` (verbatim). Active plan moved to
  `docs/plans/workflow-v2.1.md`. Backlog, PDF and GIF moved to `scratch/`.
- Loose root scripts (`status.sh`, `status-tui.sh`, `session-detail.sh`) and the
  untracked `.opencode/command/status.md` retired out of the repo to
  `~/.local/share/dwk-retired-scripts/`. D-A11 said "dotfiles", but no dotfiles repo
  exists on this host; the owner will re-home them.
- Interim gap: `/status` (from `.opencode/command/status.md`) no longer exists until
  `/dwk` ships in P1, which replaces the sessions/spend view.
- Doc reconciliation with the vacated rung: `roster/MODELS.md` (roster list, impl and
  review per-role lines matched to `models.json`, rung row set to "vacant → STOP");
  `README.md` (16 session-roster agents, file list, paragraph count and names).
- Dangling escalations fixed: `strong-design-review-alternative.md` and
  `strong-design-review.md` no longer escalate to the deleted agent. Re-deployed with
  `init.sh --global --update`.
- `.gitignore`: `/AUTONOMOUS-RUN.md` ignored (its disposition is P3).
- Evidence record: `docs/history/2026-11-26-p0-deletion-evidence.md`.

### Removed
- `roster/global-agent/strong-design-review-alternative2.md` (rung vacated).

### Fixed
- The opt-in `no_history_comments` builtin blocked history-narrating lines in the changelog itself. The changelog (`workflow.changelog`, default CHANGELOG.md) is now exempt, as the convention rule always stated.

### Verified (A1-A5 plugin probe, 2026-11-27, opencode 1.19.6)
The raw evidence is in [docs/history/2026-11-27-usage-probe/](docs/history/2026-11-27-usage-probe/VERDICT.md)
(moved out of the eval corpus in this release; it is a kit verification record, not an eval).
- A1 cost populated: holds on `github-copilot` and `ai-gateway-misc`. No estimate needed.
- A2 `mode` equals the agent name: holds.
- A3 completion fires once: does **not** hold. `message.updated` fires about three times
  per message, so the recorder dedupes by message id.
- A4 `gen/` types match the runtime fields used: holds for those fields. The v2 types were
  not compared.
- A5 a command runs a script without an LLM turn: does **not** hold. `/dwk` routes
  through `cheap-mech`, the fallback the plan named.

### Known limits
- `prices` are unsourced (null). `$?` is shown until a catchup fills them.
- `/dwk stats --by task` prints `-` for messages the project ledger cannot attribute: no session project root, or no ledger line with `task_id=<session id>` (count and causes reported in a note).
- `scripts/release.sh` prints the release steps. It does not write CHANGELOG.md or VERSION
  itself; the maintainer does, then tags (plan §5A.2 deviation).
- Module split of `init.sh` (plan §5A.4) is still pending (P6).
