---
name: scratch-workflow
description: "Autonomous-run contract for scratch/no-kit work: complete brief, no-ask execution loop, dated retro, cheap-model substitution, and the three pre-flight rules R1-R3. Triggers on: an owner hand-off with a complete autonomous brief, a repo with no dev-workflow.json (use this instead of dev-workflow), headless or supervised runs, bounded cheap-model autonomy, pre-flight launch checks."
---

# Scratch workflow (brief → execute → retro)

This is the no-kit half of global-first: when the repo has no `dev-workflow.json` at
its root, `dev-workflow` does not apply — use this skill. It also governs any run
the owner hands off as a complete autonomous brief.

Section numbers below are kept from the original `AUTONOMOUS-RUN.md` contract so
dated journal and history citations still resolve. §4 (standing pre-authorizations)
now lives in the `PREAUTH.md` template (installed by `--global` to `${CONFIG}/`,
copy-if-absent; never overwritten — owner-managed after first install); §5-§6
(journal, anti-patterns) belong to the owner in
`scratch/AUTONOMOUS-RUN-journal.md` (gitignored, never in the kit).

## 1. The brief (owner, at hand-off)

A run is autonomous when the brief answers ALL of:

- **Goal + definition of done** — verifiable criteria ("status.txt shows 10/10
  ok", "RESULTS.md + LEADERBOARD folded and pushed").
- **Budget** — wall-clock, USD, arms; hard stops. Cost is ALWAYS counted
  delegation-inclusive: parent + ALL child sessions (`session.parent_id` roll-up)
  — on live sessions this can be 12-16x the parent's displayed cost.
- **Pre-authorizations** — the exact actions the agent may take WITHOUT asking:
  commits (how many), spend caps, touchable vs protected paths (e.g. `roster/`
  stays owner-gated unless listed). **Push is never pre-authorized**: it stays
  `ask`, one explicit authorization per push (V2 D2). Standing choices are
  recorded in the `PREAUTH.md` template (installed by `--global` to `${CONFIG}/`,
  copy-if-absent; never overwritten — owner-managed after first install), one
  per run.
- **Human gates** — the short list of decisions that stop the run and wait
  (roster changes, budget overrun, scope change). Everything else is the
  agent's to decide, act on, and log.
- **Decision rules** — if-this-then-that for predictable forks (a gate fails ->
  one re-run then DNF-record; a model id dies -> probe variants, then
  skip-and-report).
- **Report contract** — what the owner reads at the end, where, in what shape:
  status + numbers + deltas + retro entry.

## 2. Execution loop (agent)

1. Plan into todos; every step carries its own objective verification.
2. Implementation through the pipeline agents (cheap-* -> review); escalation
   only on demonstrated failure.
3. Every non-trivial decision gets a one-line dated entry in the run report —
   decided, not asked.
4. Blocked: 2 attempts, then document the blocker and the workaround path.
   Never idle-wait.
5. Long waits (eval campaigns): launch in the background, monitor, report
   elapsed time. Do not hold the session hostage to a sleep loop.

**Reversibility gate — the only pre-acting review rule.** Class each decision by
how expensive it is to undo:

- *Reversible and cheap* (file edits, docs, a bench arm): act, log, let review
  catch it after the fact — reviewing evidence beats reviewing intentions.
- *Expensive to undo or deferred effect* (data deletion, migrations, publication,
  spend above cap, roster changes): reviewed BEFORE acting by a different agent
  family, plus the owner gate if §1 lists it.
- Long runs get BATCHED checkpoints instead of per-decision reviews: at every
  green step, the diff + the decision log go to one review pass. Never review
  each decision live.

## 3. Retro (agent, post-run — 10 lines max, appended to the owner journal)

- What blocked; what I had to ask that the brief could have pre-authorized.
- One-line rule updates proposed (the owner merges them into AGENTS.md / kit
  docs — dated, like every lesson in this repo).
- Template change only if a NEW recurring pattern appeared.

The journal itself is owner-owned: `scratch/AUTONOMOUS-RUN-journal.md` in the
owner's checkout (gitignored). The agent appends; it never edits the kit's
tracked prose from a retro alone.

## 7. Cheap models, near-Opus autonomy (the substitution pattern)

Owner goal (2026-11-25): autonomous runs on cheap models, "almost as good as
Opus alone". Opus's autonomy is two properties — its claims are mostly true,
and it notices when it is stuck. Cheap models do neither naturally; every
property has a mechanical substitute:

1. **Proof before claims.** No state assertion without inline evidence (command
   output, test result, screenshot). Kills the false-explanation class (the
   game-prototype failure) at the source.
2. **Objective gates force convergence.** "Done" for a step = suite green /
   probe passes / file exists — verified by a script, never by the model's own
   judgment. Cheap models wander when nothing forces a scoreboard.
3. **Different-family review at every green step.** cheap-review as supervisor,
   batched at checkpoints (see the reversibility gate, §2) — the pipeline
   pattern, run as a loop over long tasks.
4. **Bounded escalation.** A small pre-authorized budget (~$2) for ONE
   strong-model call after 2 demonstrated failed attempts. Unbounded cheap is
   more expensive than bounded strong: a game-prototype session burned $23.79 of
   uncapped children (one opus child alone: $8.93) for a partial result — supervised
   cheap + bounded escalations would have landed faster and cheaper.
5. **Delegation caps.** Per-child spend cap, max children per session,
   progress-aware stall monitor (§5 journal) — stall means
   escalate-or-restart, never idle.

The loop that ties it: a headless supervisor (script) iterating
work -> verify -> review -> commit, with stall detection and the escalation
budget as its only two exit exceptions.

## 8. Root causes of the 2026-11-25 failures — and the pre-flight rules R1-R3

The day's incidents were not bad luck; they share causes. Stated once, with the
rule that closes each.

**C1 — The kit's discipline existed as prose, not as an execution gate — for MY
own operations.** The eval arms are governed (runners enforce caps, watchdogs,
titles, probe-before-launch); every ad-hoc launch I made today (a strong-model arm, scorer
relaunches, budget sizing) was governed by nothing but my judgment. I sized a
budget below the admission rule (2x cap reservation) I had read the same hour,
and killed a self-repairing arm on a timeout I never sized to the model's
observed slowest effort.
**Rule R1 (mechanical, blocks me):** every launch passes `evals/preflight.sh`
first, which checks, in this order — (a) every `--path` the brief references is under
`--dir` (realpath; headless kills: the permission layer cannot negotiate); (b) no session
whose title matches `--title-fragment` has `time_updated` within 300 s (the live-session
guard runs only when `--title-fragment` is passed); (c) budget >= 2 x sum(caps). (d) live
children enumerated before killing any parent: caller-side at kill time, NOT
script-enforced (`preflight.sh` gates launches only, not kills).
A pre-flight failure is not advice — no launch.

**C2 — I answered from memory instead of from a command.** Three failures in
the same class, three skins: the false "untested candidates" list (never
checked the dated eval dirs), the contradictory cost quotes (never pulled the
rate table), the twice-wrong launch-time arithmetic (never re-read the
timestamps I had on screen).
**Rule R2:** any number or fact stated to the owner comes from a command run in
the same turn, or is labelled `estimate`. An assertion failure of this class
repeats on the next occasion unless the check is mechanical — the fix is not
sincerity, it is the query.

**C3 — Kill semantics.** Killing a parent CLI orphans its children (today: a
$0.24 strong-model subagent survived its dead parent, unnoticed for minutes); and no
enumeration of live sessions happened before double-launching the same task.
**Rule R3 (spelled out from C3; the source named only R1(b)/(d)):** enumerate
live children before killing any parent; never kill or double-launch while live
children of that task are unenumerated. Covered operationally by R1(b)/(d).

The rule set is deliberately 3 lines. It exists because the same class of
failure repeated 3+ times today despite honest intentions at every step —
sincerity is not a control, a gate is.
