# Bounded deep pre-validation and J1 method authoring (proposal, 2026-12-06)

Status: **PILOT APPROVED BY THE OWNER 2026-12-06 — 3-ARCHITECTURAL-TASK PILOT AUTHORIZED ("test the approach and see").** Jobs 2 and 3 may fire when their trigger occurs, with Δ logged at each occurrence; job 1 stays in scope as specified. Rung/roster creation still waits for the pilot's numbers and a separate decision (R2): the un-piloted parts propose themselves at the trigger moment and never activate alone, and this status authorizes no rung, roster or plan edit. Written in the skill's §9 block format (target file(s), exact change, evidence, acceptance check) for extraction by a fresh kit-repo session.

## Three distinct jobs, one deep seat

The pattern is **gate → bounded deep pass → blind cheap validation → cheap scale-out** (`scratch/BACKLOG-external-ideas.md:534` pattern, §2.2's `+1` blind instance). Only job 2 and job 3 use the deep seat; job 1 is deliberately cheap.

1. **Brief-check — cheap, ~$0.01, before each rigorous/architectural wave.** Validate the execution-first brief: settled facts inlined rather than pointed at, no open verification left in it, reading capped to the files it edits (SKILL.md §1, "Implementation briefs are execution-first"). This is the direct anti-incident measure; deep is useless here and is not to be routed to it.
2. **Design/contract pre-validation — deep (opus), $4 cap, one pass, ≤1/task.** Targets the contract-contradiction hole class deep catches that cheap review does not (owner incident evidence, `scratch/BACKLOG-external-ideas.md`). Decidable trigger: **rigorous + architectural** (SKILL.md §1, "Architectural tasks") **AND (forecast >$4 OR a contested major OR an owner call)**. A `deep-gate` decision-log entry precedes the spend (plan §2.6). Family rule: deep = `claude` ⇒ never on a wave whose design was produced by claude; owner override only. Output: contract/design holes with `file:line`, not brief prose.
3. **J1 method authoring — deep designs, cheap executes.** Already drafted as J1 with SKIP by default (R2) at `workflow-v2.1.md:48-52,133`: the incident showed instruction-level designs produced by the strong rungs' recoveries and transcribed cheaply 6/6 healthy, so the relay worked there; neither the seat design nor a general relay claim is proven by that incident — the relay was never measured, and both are proposed here on the backlog's evidence. Conditions: output is a **reusable METHOD FILE entry** (plan §2.4), never brief prose; **blind cheap validation before scale-out** (plan §2.2's `+1` instance); decidable trigger: a recurring class with **n ≥ 81-401** instances (plan §2.2's amortization consequence) or a one-off high-risk **dead-wave >$4**. Deep's output is a file, and the cheap instance that validates it is run without deep's reasoning in context.

## Extractable block

**Target file(s)**: initially NONE outside the task ledger — the pilot is measurement, not a kit change. On adoption only, after the pilot numbers: `docs/plans/workflow-v2.1.md` (J1 gate/J4 row as decided), `roster/models.json` and generated `roster/MODELS.md` if a new rung is warranted, and a new `workflow/agent/*` prompt only if the human approves a rung. The pilot itself writes only `INPROGRESS.md` decision-log entries, the method-file entries (if job 3 fires) and their validation artifacts.

**Exact change**: on the next **3 architectural tasks**, and only where the triggers above actually fire, the owner is offered: job 1 before each rigorous/architectural wave; job 2 on the design once; job 3 for a qualifying class. Each job logs its gate line, cost and result in the decision log; job 2 and job 3 log **Δ = holes found × cost avoided**, with the ledger reference as the home of the number (§3), not a restatement. No rung, roster entry or plan edit is made during the pilot. A rung decision follows with the three tasks' numbers, or an explicit no-rung conclusion if the gates never fire or Δ is unmeasured.

**Evidence**: the 2026-11-28 dead-session incident (`docs/history/2026-11-28-empty-returns/INCIDENT.md:22-25`; `scratch/BACKLOG-external-ideas.md:533`) — instruction-level designs produced by the strong rungs' recoveries were transcribed cheaply 6/6 healthy, but the relay was never measured; J1 stays SKIP until Δ is measured (R2). The contract-contradiction hole class deep catches that cheap review does not (`scratch/BACKLOG-external-ideas.md:532`) is the target. Plan §2.2 (`workflow-v2.1.md:145-197`) supplies the decidable gate, the $4 cap's derivation (D-A1), the n ≥ 81-401 amortization threshold and the blind-validation instance; the file-eval catchup campaign (Neon ×4 efforts + Carbon screening) can serve as a family-comparison bench. Brief-check's ~$0.01 cost and its anti-incident rationale come from `scratch/BACKLOG-external-ideas.md:531`.

## Acceptance check

1. No-auto-activation holds: each job is offered to the owner at its trigger and is skipped unless the owner says yes; the pilot log shows SKIP reasons where a trigger did not fire.
2. Every deep pass has a decidable trigger (rigorous + architectural + one of forecast >$4 / contested major / owner call; or job 3's n ≥ 81-401 / dead-wave >$4), a `deep-gate` entry BEFORE spend, one pass, ≤1/task, $4 cap.
3. Job 1 stays cheap (~$0.01) and never routes to deep; a deep brief-check is a failed acceptance.
4. The family rule holds: deep = `claude` never runs on a claude-produced wave, barring a recorded owner override.
5. Job 3 outputs a reusable METHOD FILE entry and a blind cheap validation result before any scale-out; brief prose as output fails acceptance.
6. Three architectural tasks are logged with Δ (holes found × cost avoided) and ledger references, and the rung decision — adopt with numbers, or no rung — is written from those numbers. No rung/roster/plan edit exists before that decision.

**Decision required**: approve or reject the pilot. Approval is permission to offer the jobs, not permission to activate them.
