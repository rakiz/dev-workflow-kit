# PREAUTH — standing pre-authorizations

<!-- Owner fills this once; the agent reads it at every autonomous run.
     Template source: roster/templates/PREAUTH.md. Intended install destination:
     ${CONFIG}/PREAUTH.md (${OPENCODE_CONFIG_DIR:-~/.config/opencode}/PREAUTH.md).
     Global install wiring lands with the global-deploy step (P3 step 10); until
     then this template is shipped as source and copied by hand.

     Only tick what the owner truly grants in advance. Anything unticked stays
     `ask`. The brief (scratch-workflow skill §1) can add per-run grants; it
     cannot widen a standing one. -->

## Grants (owner, once)

- [ ] commit without asking on this repo — one authorization covers the task's
      validated waves (autonomous profile), never a different task.
- [ ] per-campaign spend cap: $____ (fail-closed budget in the campaign json)
- [ ] freely editable: `evals/`, docs; owner-gated: `roster/`, `init.sh`

## Never pre-authorized (V2 D2 push fix)

Push stays `ask` even in the autonomous profile: pre-draft the push request,
then ask once per push. One authorization covers exactly ONE push — never
batched, never inferred from a commit authorization or an earlier push. The
line below is a reminder, not a grant:

- [ ] push without asking — **NOT AVAILABLE**; this box must remain unticked.

<!-- Agent: the brief names any additional per-run gates (human gates, protected
     paths, decision rules, report contract). Report at the end which standing
     grants were used and which pushes needed a fresh authorization. -->
