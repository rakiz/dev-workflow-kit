# Models

Why each agent role runs the model it runs. `roster/models.json` is the single
source of truth for the default models — `init.sh` injects them into the
installed agents at install time. To change a default, edit `roster/models.json`;
do not hardcode a model anywhere else. The defaults reflect the author's
providers (Fireworks, GitHub Copilot) — swap freely via `roster/models.json`.

Use this page as the yardstick when a configured model becomes unavailable and
a replacement must be chosen: same role, comparable cost per MTok, and for
`review` must be a different model lineage than `impl`.

## Effective roster (generated)

<!-- BEGIN GENERATED: roster -->
The block below is generated from `roster/models.json` by `roster/build.sh` — do not edit it by hand.

**Project seats** (`.opencode/agent/`, `init.sh` project mode):

| Seat | Model | Variant | Family |
|---|---|---|---|
| `impl` | `fireworks-ai/accounts/fireworks/models/hy4-flash` | — | hy4 |
| `review` | `fireworks-ai/accounts/fireworks/models/ultramarine-1-flash-us` | — | ultramarine |
| `explore` | `fireworks-ai/accounts/fireworks/models/hy4-flash` | — | hy4 |
| `design-review` | `fireworks-ai/accounts/fireworks/models/hy4-flash` | — | hy4 |
| `deep` | `github-copilot/claude-opus-5.5` | — | claude |

**Global roster** (`roster/global-agent/*.md`, `init.sh --global`):

| Agent | Model | Variant | Family |
|---|---|---|---|
| `cheap-code` | `fireworks-ai/accounts/fireworks/models/hy4-flash` | — | hy4 |
| `cheap-design-review` | `fireworks-ai/accounts/fireworks/models/hy4-flash` | — | hy4 |
| `cheap-design` | `github-copilot/claude-haiku-5.5` | medium | claude |
| `cheap-mech` | `fireworks-ai/accounts/fireworks/models/hy4-flash` | — | hy4 |
| `cheap-review` | `fireworks-ai/accounts/fireworks/models/ultramarine-1-flash-us` | — | ultramarine |
| `deep` | `github-copilot/claude-opus-5.5` | — | claude |
| `strong-code-alternative` | `github-copilot/claude-haiku-5.5` | high | claude |
| `strong-code-alternative2` | `github-copilot/claude-opus-5.5` | — | claude |
| `strong-code` | `fireworks-ai/accounts/fireworks/models/inkling-2-small` | — | inkling |
| `strong-design-alternative` | `fireworks-ai/accounts/fireworks/models/qwen3p8-max` | high | qwen |
| `strong-design-alternative2` | `github-copilot/claude-opus-5.5` | — | claude |
| `strong-design-review-alternative` | `fireworks-ai/accounts/fireworks/models/inkling-2-small` | — | inkling |
| `strong-design-review` | `fireworks-ai/accounts/fireworks/models/muse-spark-open` | max | muse |
| `strong-design` | `fireworks-ai/accounts/fireworks/models/minimax-m3p1-flash` | max | minimax |
| `strong-review-alternative` | `fireworks-ai/accounts/fireworks/models/qwen4-max` | high | qwen |
| `strong-review-alternative2` | `fireworks-ai/accounts/fireworks/models/qwen3p8-2p4t-a95b` | xhigh | qwen |
| `strong-review` | `github-copilot/claude-sonnet-5.5` | medium | claude |
<!-- END GENERATED: roster -->

## Two scopes

`models.json` models two independent rosters:

- **Project roster** — the flat top-level map (`impl`, `review`, `explore`,
  `design-review`, `deep`), installed into a project's `.opencode/agent/` by
  `init.sh`. The pipeline agents of a project that adopts the kit.
- **Global roster** — the `"global"` section (`cheap-code`, `cheap-design`,
  `cheap-design-review`, `cheap-mech`, `cheap-review`, `deep`, `strong-code`,
  `strong-code-alternative`, `strong-code-alternative2`, `strong-design`,
  `strong-design-alternative`, `strong-design-alternative2`,
  `strong-design-review`, `strong-design-review-alternative`,
  `strong-review`,
  `strong-review-alternative`, `strong-review-alternative2`),
  the session-level roster installed into
  `${OPENCODE_CONFIG_DIR:-$HOME/.config/opencode}/agent/` by `init.sh
  --global`, available in every opencode session.

The two name sets are disjoint, and that is by design: the project roster
keeps its pure function names (`impl`, `review`, `deep`, ...), while the
global roster is distinguished by its price-class prefixes (`cheap-` for
bulk work, `strong-` for escalation and audit rungs) — a name exists in at
most one scope. In a project that ships its own pipeline agents, the
project-level agents are the intended pipeline; the global roster remains
the fallback for projects (or ad-hoc work) without the kit's pipeline — the
roster agents' descriptions say so explicitly. Each scope has its own lock
file next to its own agents, so the two rosters sync independently through
`--update` (`--update --global` for the roster).

## The cost logic of the kit

The explicit goal of the kit is to **lower the cost of AI sessions**. Direct
Anthropic models are excellent but expensive; they are reserved for the rare
escalation path (`deep`). The bulk of the work (implementing, reviewing,
exploring) runs on much cheaper models — a good frontier model costs a
fraction of a top-tier model per MTok, and the pipeline is designed so that
quality is recovered by review and escalation, not by expensive generation.

## Eval 2026-09-29 — full matrix (basis for the choices below)

Full protocol, seeded tasks, logs and per-task rankings: the 2026-09 campaigns
are folded into the eval 2026-09 aggregate (9 models x 4 tasks,
45 runs, objective scoring against seeded defects); the 2026-09* raw dirs are
retired (kit git history only). Standing decision rule that came
out of it: **price beats speed** — when two models sit in the same quality
tier, the cheaper one takes the role, and effort variants that keep quality
while cutting cost are applied (review runs at the cheapest effort that
catches everything — see the review section below). The ladders below are
eval-day history: the deployed seats are the generated table above, re-seated
from the 2026-12-04 campaign in 0.9.6.

Per-task cost ladders (each rung = a quality tier up):

- **Orchestration** glm $0.009 → s5.5 `high` $0.192 → opus $0.309
- **Impl** glm $0.007 → s5.5 `high` $0.122 → opus $0.252
- **Review** (impl = glm, cross-lineage only) haiku `default` $0.0063 → glm
  `high` $0.008 → s5.5 `medium` $0.119 → grok $0.200 → opus $0.236
- **Design-review** deepseek $0.006 → 1017 `medium` $0.014 (10-19: 10/10-0FP
  at all efforts, took the strong rung from sol) → s5.5 `medium` $0.124 →
  grok $0.085 (priced lower, quality tier judged higher) → opus $0.228

`deepseek` re-baselined 2026-09-30 after a Fireworks effort-mapping fix
(default effort = new `high`): $0.033 4-task, quality equal, default kept —
folded into the eval 2026-09-30 aggregate (2026-09* raw dirs
retired, kit git history only).

Hard-won facts worth re-reading before any swap: effort at `low` on a Claude
model means fewer tool calls — it skips reading code and then hallucinates
structure (s5.5 `low` was eliminated from orchestration for exactly this);
in the 2026-09 eval `xhigh` never paid for itself on any task there — the
2026-12-04 campaign did pin `max` on strong-design-review, so treat that as an
eval-specific finding, not a law; descending effort on opus via
github-copilot is not honored (no cost drop), only `xhigh` raises the price.

## Per-role rationale

### impl — `fireworks-ai/accounts/fireworks/models/hy4-flash` (family: hy4, no variant)

The bulk implementer: most tokens spent in a session end up here, so this is
where cheapness matters most. hy4-flash took the seat from haiku-5.5 in the
0.9.6 overhaul: production telemetry put haiku's real price at $0.078/MTok
blended (x8 its advertised rate), with a 5x step past 100K tokens driving 95%
of the bill. hy4 scored I2-RG4 11/14 at $0.017/task on an assumed flat price
curve (to be confirmed by the context-profile pipeline) — a small bench gap
inside a large price argument, not a quality claim. Any replacement must stay
in this price class; a premium model here defeats the kit's cost goal even if
it scores higher. Fallback if hy4 regresses: inkling-2-small `default` (I2 13
at $0.082 — the measured strong rung, so use it only when the work needs it);
returning to haiku requires its cliff-free price to be restored.

### review — `fireworks-ai/accounts/fireworks/models/ultramarine-1-flash-us` (family: ultramarine, no variant)

The mandatory re-reader of impl's work. Deliberately a **different model
lineage than impl**: models from the same family tend to share blind spots —
the same misreadings, the same confident mistakes. A reviewer of a different
lineage catches what the implementer's family systematically misses. Keep that
property when replacing either side: the rule is family-agnostic (reviewer
family ≠ producer family). Current pairing, per `models.json`: impl `hy4-flash`
(hy4) → review `ultramarine-1-flash-us` (ultramarine); hy4 → ultramarine
satisfies it on both the project and the global bulk pairs. ultramarine
replaced minimax-m3p1-flash `xhigh` (IR 4.0 at $0.047/task): IR 4.25 with 3/3
seeded defects at $0.014 and about 34 s per review — better recall at a third
of the price. Review gates fail silently, so floor recall plus cross-lineage
pairing is the protection.

History: the 2026-10-07 eval (folded into the 2026-09 aggregate,
raw dir retired) measured haiku `default` in the review role — 3/3 seeded
defects at $0.0063 per 4-task run. Haiku is no longer a review or volume-impl
model; those numbers are that eval's, not the current seat's. Fallback
reviewer for hy4-produced work: minimax-m3p1-flash `xhigh` (IR 4.33 on the
earlier grid), then strong-review (sonnet `medium`) for a deeper pass.

### explore — `fireworks-ai/accounts/fireworks/models/hy4-flash` (family: hy4, no variant)

Read-only localization work: find symbols, trace a flow, correlate substantial
code or documentation, summarize. High volume, low stakes, cheapest acceptable
model wins. hy4-flash inherited the seat when deepseek-v4.1-flash was retired
by its provider; it keeps exploration in the kit's cheap tier with no >100K
price cliff. Cost and recall matter more than depth here: the output goes back
to a model that will read the code again. Any replacement must be cliff-free
in the same price band; never route exploration to a premium reasoning model
by default. Fallback if it regresses: any cheap cliff-free model in that band,
with inkling-2-small `default` (I2 13 at $0.082) as the measured stronger option.

### design-review — `fireworks-ai/accounts/fireworks/models/hy4-flash` (family: hy4, no variant)

Critiques an approach before code is written, when changing course is still
cheap. The 2026-12-04 campaign resolved the family-rotation gap on the design
axis: minimax-m3p1-flash remained the strong-design producer, so it could no
longer review minimax designs; hy4-flash took both cheap design-review seats
(project `design-review` and global `cheap-design-review`) at DR2 9 with no
false positives. It is a different lineage from the design producer, which is
what makes the critique independent; sharing hy4's family with the implementer
is fine here — a design critique is not an impl review, and the family rule
that binds is reviewer ≠ design producer. For a high-stakes design, escalate:
`strong-design-review` (`muse-spark-open` `max`, DR2 10/10 with 10/10 seeded
categories) → `strong-design-review-alternative` (`inkling-2-small`, DR2 8.5),
then the human — the `-alternative2` rung was deleted in P0, so the ladder
stops there. Fallback if the floor regresses: inkling-2-small `default`
(DR2 8.5), then muse-spark-open `max`; never a model from the design
producer's family.

### deep — `github-copilot/claude-opus-5.5` (family: claude)

Consult rung, run only on the human's explicit per-occurrence authorization
(SKILL.md §1 deep-gate); not on the escalation ladder — when the cheap →
strong → alternative ladder is exhausted, the orchestrator asks the human
before any deep consult. Runs rarely, so it is the one place where a top
reasoning model is affordable and worth it. Anthropic models are the natural choice here —
the kit still avoids paying premium prices anywhere else. It runs the same
top Claude as the global roster's strong rungs, at the model's default
reasoning effort (no `variant`).

### Provider routing (AI Gateway vs direct)

`roster/models.json` currently uses `fireworks-ai/...` direct ids for every
Fireworks-hosted model on the roster (hy4-flash, ultramarine-1-flash-us,
inkling-2-small, muse-spark-open, minimax-m3p1-flash, qwen4-max, qwen3p8-max,
qwen3p8-2p4t-a95b); the GitHub Copilot ids are direct as well. There are no
`ai-gateway-misc` ids in the deployed roster: the gateway ids it used to carry
(glm flash, the deepseek flashes, pro) left with the seats they held, and
deepseek was retired by its provider in the 0.9.6 overhaul. The gateway was
~19% cheaper per MTok catalog and −20% measured on a T2 run (commit 06bed70
rationale); if a model becomes available on both routes, check the current
gateway catalog price before switching and verify the id resolves — the old
pro id did not. Eval costs in the historical aggregates keep their eval-day
provider labels: they are records, not routing advice.

## Global roster (session agents) — the 4-tier grid

The session roster is a 2D grid: **function** (design / design-review /
code / code-review / mech, plus orchestration = the session's default model, not an
agent) x **tier** (`cheap-` = bulk work, `strong-` = escalation, `-alternative`
= stronger + fresh family, `-alternative2` = terminal rung before human).
The holders below are the deployed seats from `roster/models.json`, with scores
and prices from the 2026-12-04 campaign; older grid2 decisions are labelled by
date. Eval basis for those older decisions: eval 2026-09 (aggregate;
2026-09 campaigns folded there; raw dirs retired).

Two rules bind the whole grid:

- **Lineage**: the reviewer of a work product is never from the family of its
  producer — review rung N reviews impl rung N's output from a different
  family, and each escalation rung N is a different family than rung N-1
  (fresh eyes on what the previous family already missed). (Exception: the
  `-alternative` re-review rung may share the producer's family — the
  fresh-family pass already happened at the previous rung.)
- **Price over speed**: when two models sit in the same quality tier, the
  cheaper one takes the role (the 2026-09 eval had glm/gemini `low`/deepseek
  for bulk; after 0.9.6 the bulk tier is hy4-flash and deepseek is retired,
  but the rule stands: claude only where depth is the point).

<!-- BEGIN GENERATED: tier-grid -->
The grid below is generated from `tier`/`function`/`description`/`next` in `roster/models.json`; scores and costs come from `roster/fragments/leaderboard-seats.json`. Do not edit it by hand.

| Function \ tier | cheap | strong | alt | deep |
|---|---|---|---|---|
| design | `cheap-design` **claude-haiku-5.5** `medium` — 8.08/11 @ ~$0.02 — First design draft — options, tradeoffs and rollout — before any code exists. (next → `strong-design`) | `strong-design` **minimax-m3p1-flash** `max` — 8.5/11 @ $0.15 — Strong design author for architectures cheap-design cannot settle. (next → `strong-design-alternative`) | `strong-design-alternative` **qwen3p8-max** `high` — 8.0–9.25/11 (executed proofs) @ $1.25 — Fresh-family design escalation after strong-design fails or expresses doubt. (next → `strong-design-alternative2`) | `strong-design-alternative2` **claude-opus-5.5** — 9.58/11 @ $1.82 — Terminal design author before the human; states what a human must decide. (next: stop) |
| design-review | `cheap-design-review` **hy4-flash** — 9/14 (0 FP) @ n/r — Read-only critique of an approach before code is written; the cheap design-review floor. (next → `strong-design-review`) | `strong-design-review` **muse-spark-open** `max` — 10/14 (10/10 categories) @ n/r (IR $0.07) — Deeper design critique for work the cheap floor cannot settle; read-only. (next → `strong-design-review-alternative`) | `strong-design-review-alternative` **inkling-2-small** — 8.5/14 @ n/r (IR $0.016) — Cross-vendor design re-review; the design-review ladder stops here. (next: stop) | **vacant → STOP** — Vacant deep design-review slot — the ladder stops here. (next: `stop`) |
| code (impl) | `cheap-code` **hy4-flash** — 11/14 @ $0.017 — Bulk implementer for large-context, multi-file work; pair with cheap-review before trusting the result. (next → `strong-code`) | `strong-code` **inkling-2-small** — 13/14 @ $0.082 — Strong implementer after cheap-code stalls or a major review finding; fresh-family step follows on failure. (next → `strong-code-alternative`) | `strong-code-alternative` **claude-haiku-5.5** `high` — 8.83/14 @ ~$0.15 — Fresh-family implementer after strong-code fails or expresses doubt. (next → `strong-code-alternative2`) | `strong-code-alternative2` **claude-opus-5.5** — 8.5/14 @ $0.95–1.82 — Terminal implementation rung before the human; states what a human must decide. (next: stop) |
| mech | `cheap-mech` **hy4-flash** — 11/14 @ $0.017 — Small mechanical, well-scoped edits; ambiguous work goes sideways to cheap-code, not up the ladder. (next → `cheap-code`) | — | — | — |
| code-review | `cheap-review` **ultramarine-1-flash-us** — 4.25/5 (3/3 defects) @ $0.014 — Read-only review floor for cheap-code output, from a genuinely different model lineage. (next → `strong-review`) | `strong-review` **claude-sonnet-5.5** `medium` — 4.75/5 (4 valid runs) @ $0.09–0.10 — Deeper implementation review from a different lineage than strong-code. (next → `strong-review-alternative`) | `strong-review-alternative` **qwen4-max** `high` — 4.0/5 (0 FP) @ $0.10 — Lineage-valve re-review of strong-code-alternative output; read-only. (next → `strong-review-alternative2`) | `strong-review-alternative2` **qwen3p8-2p4t-a95b** `xhigh` — 4.0/5 @ $0.95–1.19 — Terminal read-only code audit before the human. (next: stop) |
| advisor | — | — | — | `deep` **claude-opus-5.5** — &mdash; @ ~$1.50 — Human-authorized bounded consult, off the escalation ladder; stop and ask the human. (next: stop) |
<!-- END GENERATED: tier-grid -->

The dated decision records below (v2 2026-11-17, final 2026-11-19) are history:
0.9.6 superseded the seats it changed, and the generated table above is the
deployed roster. They are kept for the lineage and price-over-speed reasoning.

**Roster v2 (owner-validated 2026-11-17)** — six seats changed on the
bench-v3 full-grid evidence (eval 2026-11-16, grid2 scores — cell-level
source of truth): `cheap-code` glm→**haiku** `default` (I2 7.5 vs 5.5,
cheaper), `cheap-review` haiku→**glm** `low` (forced lineage swap: impl and
review can no longer both be claude-family), `cheap-design` glm→**haiku**
`medium` (glm cannot author designs: ≤1/11 at every effort), `strong-design`
s5.5→**1017** `high` (8.25 vs 7 at a quarter of the cost),
`strong-design-review` 1017→**minimax** `xhigh` (11.5/14 vs 5.5),
`strong-design-alternative` terra→**hydrogen** `high` (6 vs 4 on D; hydrogen
is REFUTED for review rungs — IR 1–2 FP/run — keep it off review seats).
The hard rule is unchanged: **impl and review are never the same family**.

**Roster final (owner-validated 2026-11-19)** — five seats changed on the
grid2 panel evidence (eval 2026-11-16, grid2 scores — cell-level source
of truth; confirmation runs r91–r94, m83/m84):

1. `cheap-review` glm `low` → **minimax `xhigh`** (IR 4.33 bonus-inclusive,
   clean 3/3 runs, @ $0.014/task). Rationale: gates fail silently — floor
   recall is the protection, and the bonus-inclusive mean is the best recall
   measured at floor price. glm `low` (2.5) leaves review; it stays documented
   as the lineage-legal fallback reviewer for deepseek/gemini-produced work.
2. `strong-review` glm `high` → **sonnet `medium`** (IR 4.75 — 4 valid runs
   5;5;4;5, trace restored — @ $0.09/task). Rationale: a fresh family vs the
   minimax floor it escalates from; the rung above the floor is never the
   floor's own family.
3. `strong-review-alternative` sonnet `medium` → **1017 `high`** (IR 3.62
   bonus-inclusive @ $0.016/task). New holder — the lineage-legal fallback
   rung: deepseek reviews claude/glm/minimax-produced work. muse `medium`
   (IR 4.56 re-folded 11-20 from 3.75, 4 valid runs) scores higher but at 5–7× the cost — price wins
   at near-parity.
4. `strong-design-alternative` hydrogen `high` → **sonnet `high`** (D 8.4 in the
   cell — clean re-fold 8 (owner ruling 11-20) + H4 fold v3 +0.4 (039850d; 2026-11-19 RESULTS §7.3) — 4 runs 7.5;DNF;8.5;8.5, r92 DNF, 30-min watchdog required — @ $0.83/task).
   Rationale: hydrogen's 5.5 sits below the cheap tier (haiku medium 8.08) —
   an escalation rung below the floor it escalates to is not an escalation.
5. `strong-code-alternative` sonnet `high` → **haiku `high`** (I2 8.83/14 @
   ~$0.15/task; RG4 2-family panel 13.5/14 — ties opus at 13.5, see RESULTS §7.1 — the capability step above cheap-code (RG4 11.75)). Sonnet `high`
   left the code ladder for `strong-design-alternative`; it holds no code
   rung.

Unchanged: `strong-code` minimax `xhigh` (7.04 re-folded 11-20),
`strong-review-alternative2` qwen `xhigh` (IR 4.0 — 2 runs 4;4, misses
seeded-3 both runs), orchestration glm `high` (O 7). The hard rule is
unchanged: **impl and review are never the same family**.

**Project vs global — impl/review pairing.** Both rosters now pair hy4-flash
with ultramarine-1: the project roster pairs `impl` `hy4-flash` / `review`
`ultramarine-1-flash-us` (`models.json` "impl" / "review"), and the global
roster pairs `cheap-code` `hy4-flash` / `cheap-review` `ultramarine-1-flash-us`.
The 0.9.6 overhaul moved both bulk impl seats off haiku (real price
$0.078/MTok and a 5x >100K cliff) and both review floors off minimax `xhigh`
(IR 4.0 at $0.047 → IR 4.25, 3/3 defects at $0.014). Both satisfy the only
invariant that matters: **the reviewer's family differs from the implementer's**
(hy4 → ultramarine; minimax `xhigh` remains a lineage-legal fallback reviewer
for hy4-produced work). The scopes sync independently (`--update` vs
`--update --global`).

Abbreviations (`models.json` model values and the dated benches cited above):
s5.5 = claude-sonnet-5.5, opus = claude-opus-5.5, haiku = claude-haiku-5.5,
hy4 = hy4-flash, inkling = inkling-2-small, ultramarine = ultramarine-1-flash-us,
muse = muse-spark-open, M3.1 = minimax-m3p1-flash, qwen4 = qwen4-max,
qwen = qwen3p8-2p4t-a95b, qwen3p8 = qwen3p8-max, glm = glm-5p3-flash (gateway
id fw-glm-5.3-flash; off the roster), sol = gpt-6.1-sol (off roster 10-26 —
dominated by terra), grok = grok-4.7 (shelf), pro = deepseek-v4-pro (off roster
11-16: old gateway id dead AND the reported direct-Fireworks equivalent probed
404 — restore only when an id actually resolves), 1017 = deepseek-v4p1-flash-1017
(provider-retired 2026-12), argon = gemini-4-argon (replaced on
strong-design-review-alternative 2026-12), hydrogen = gemini-4-hydrogen (off
roster 11-17), terra = gpt-6.1-terra.

Eval 2026-09-30 addendum — qwen and pro join as the 7th/8th families
(folded into the eval 2026-09 aggregate; 2026-09* raw dirs
retired, kit git history only): qwen
`xhigh` is the best review ever measured here (3/3 seeded + 2 bonus defects,
each proven by executed snippets, $0.151 — grok's 3/3+2 without proofs was
$0.200); pro `high` matches qwen-tier design-review (10/10 seeded flaw
categories at `none`/`high`, $0.047–0.058 vs grok's $0.085). Effort facts:
qwen `xhigh` pays for itself on review/T1 only; pro `max` never pays
(shallower T4 than `none` at equal price). Both models kept while
accessible; **grok is the documented fallback for both `alternative2`
rungs**: the team's internal managed-settings draft whitelists pro
but not qwen, so when the managed layer lands on a machine,
swap `strong-review-alternative2` back to grok.

Eval 2026-10-14 addendum — gemini-4-argon `high` takes the
`strong-design-review-alternative` rung (was s5.5 `medium`): argon `high` T4
9/10 average over 2 runs (10, 8) at ~$0.09/task vs s5.5's ~$0.13 — rung
swap, one more distinct lineage in the cross-review chain.

2026-11-25 maxfill: effort `max` measured (5 benches, 2-family panel) — 1017: ≈ its `high` everywhere, no re-seat; minimax: non-monotone (D 8.5/11 best measured at $0.149/task, I2-RG4 2.0/14 collapse, DR2 7.5) — seats unchanged, detail eval 2026-11-25 (RESULTS).

### Escalation semantics

Rung N+1 is invoked only when rung N failed, stalled or expressed doubt —
never speculatively. Invoke rung N+1 with rung N's output attached — the
escalation reads what the previous rung already produced. The
`-alternative2` rung is the step before human intervention; its output must
state what a human must decide.

Eval-backed highlights (dated bench results, kept for the reasoning, not as
seat claims): in the 2026-09 eval glm `high` reviewed claude diffs 3/3+4 at
$0.008 — then the grid's best deal, eligible because it reviewed claude, never
glm; glm is off the roster now. Haiku 5.5 `default` was the review floor in
the 2026-10-07 eval (see the 2026-09 aggregate); that floor and haiku's
volume-impl seat were both re-seated in 0.9.6. kimi-k3 is design/impl-capable
but 2/3 as a reviewer — never a code-review role; design-review is scored
separately; terra and fable-5.1 are out (dominated / too expensive). A cheap
reviewer does miss things (2/3 models exist) and will not know it — protection
is structural: cross-lineage pairing, small routine diffs, and escalation
triggered by findings/tests/user, never by the reviewer's self-assessment.

## Reasoning effort (`variant`)

opencode agents accept an optional `variant` frontmatter field — the
reasoning effort a model runs at, for models that support it (allowed values
are model-dependent: `none`, `low`, `high`, `xhigh`, `max`, ...).
`roster/models.json` carries the kit's default per role; `init.sh` injects it
into the installed agent next to the `model:` line. Roles without a `variant`
entry get no `variant:` line at all.

- **impl — no `variant` entry.** The bulk implementer is high volume by design:
  most of a session's tokens are spent there, so the seat is chosen by price
  class (hy4-flash), not by a reasoning-effort pin. Routine implementation
  needs no extra budget — the misses are recovered by review, not by slower
  generation. Keep impl briefs short: long contexts are where cheap tiers
  stop being cheap.

The global roster carries its variant defaults in `roster/models.json`'s
`"global"` section; the deployed pins are the measured arms from the
2026-12-04 campaign (older eval-day pins appear in the dated history above):

- **No `variant` entry (9 roles):** `cheap-code`, `cheap-mech`, `cheap-design-review`
  (all hy4-flash), `cheap-review` (ultramarine-1-flash-us), `strong-code` and
  `strong-design-review-alternative` (inkling-2-small), `strong-code-alternative2`,
  `strong-design-alternative2` and `deep` (opus).
- **Pinned:** `cheap-design` haiku `medium` (D 8.08), `strong-code-alternative`
  haiku `high` (I2 8.83), `strong-review` sonnet `medium` (IR 4.75),
  `strong-review-alternative` qwen4-max `high` (IR 4.0),
  `strong-review-alternative2` qwen3p8-2p4t-a95b `xhigh` (IR 4.0),
  `strong-design` minimax `max` (D 8.5), `strong-design-alternative`
  qwen3p8-max `high` (D 8.0–9.25), `strong-design-review` muse-spark-open
  `max` (DR2 10/10).

When a replacement model is picked through the availability menu, `init.sh`
leaves the variant untouched — a different model may use a different effort
scale, so check the `variant:` line manually.

- **Historical effort pin (2026-10-16): glm-5.3-flash ran `low` for
  cheap-design and `high` for cheap-code/impl/strong-review** (the gateway
  exposed no `default` variant for that id). glm is off the roster since
  0.9.6; the reusable finding is that effort is non-monotone — on the design
  bench `high` degraded T4 to 6/10 from `low`'s 8/10 — so a bulk rung's effort
  is raised only on a bench result, never by assumption (eval 2026-10-16,
  RESULTS §T2).

## Replacing a model

A replacement is a reasonable equivalent when:

1. **Same role** — it must serve the same step of the pipeline (cheap bulk
   work for impl/explore, cross-lineage checking for review, top reasoning
   for deep).
2. **Comparable cost per MTok** — for impl/review/explore, cheaper is the
   point; do not "upgrade" a bulk role to a premium model.
3. **Lineage** — for review, keep a lineage different from impl's (shared
   blind spots defeat the review step). For the other roles, lineage is free
   to change.

   Each installed agent file carries its model family as a header line
   (`# Model family: <family>.`, injected by `init.sh` right after the
   `model:` line and derived from the model actually in effect), so lineage
   is readable at runtime instead of only in this page. An orchestrator
   dispatching a review must read the author's family and the reviewer's
   family header from the installed agent files and check they differ before
   dispatch — dispatching a same-family review is a RULE-DEVIATION that must
   be justified like any other, with the grid's one documented exception:
   the `-alternative` re-review rung may share the producer's family (the
   fresh-family pass already happened at the previous rung, see the Lineage
   rule above).

When `init.sh` finds a configured model unavailable in the target
installation, it proposes candidates from the same provider and family; this
page is the reference for judging them.
