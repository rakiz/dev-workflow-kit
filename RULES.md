# RULES.md — this repository's operating invariants

Rules for developing THIS repository — the templates shipped to consumer projects live under workflow/templates/.

`MUST`, `MUST NOT`, `SHOULD` and `MAY` carry their RFC 2119 meanings. These rules bind the kit itself, not the projects that install it.

1. **Pipeline (R1).** All implementation MUST go through the pipeline: `cheap-code` produces the change, and `cheap-review` MUST review every pass. The orchestrator MUST NOT hand-code, even for a "small and mechanical" edit — use `cheap-mech` for those. A major review finding MUST be escalated.
2. **Commits (R2).** A commit MUST happen only with the owner's explicit authorization. One authorization MAY cover several consecutive commits within the same authorized task; it never covers a different task (as SKILL.md §6 states for consumer projects).
3. **Pushes (R3).** Each push MUST have its own explicit authorization. Pushes MUST NOT be batched, inferred from a commit authorization, or inferred from an earlier push (as SKILL.md §6 states for consumer projects).
4. **History (R4).** History MUST be forward-only: no rewrites, no force-push, no interactive rebase of published commits. A correction lands as a new commit — sole exception: purging a leaked secret, with the owner's explicit per-occurrence authorization (bench precedent: evals/2026-11-16/RESULTS.md:232).
5. **Scope (R5).** Changes MUST stay within the touched files. No opportunistic refactor, adjacent fix or "while I'm at it" edit without an explicit owner yes.
6. **Language (R6).** All tracked files, agent prompts, comments and config MUST be written in English, regardless of the conversation language, except verbatim historical/archival content (e.g. docs/history/2026-12-04-roster-proposal.md, moved as evidence).
7. **Deep consults (R7).** A deep (opus) consult MUST NOT be a default rung; it requires the human's explicit authorization for that occurrence.
8. **Templates (R8).** Shipped templates under `workflow/templates/` MUST NOT be edited to suit one consumer project; project-specific choices belong in that project's own copy.
9. **Migration fail-closed (R8a).** The shipped-files migration keeps an ambiguous or customized shipped file as a shadow (customized wins, never overwritten), excludes it from auto-sync and reports it via `--doctor`; orphans are backed up and pruned, never silently recreated.
10. **Hygiene (R9).** Tracked files MUST NOT contain secrets, machine-specific paths or personal identity (the LICENSE copyright line excepted — it is the owner's deliberate authorship claim). Machine-specific config stays local and gitignored.
11. **Gates (R10).** A task MUST NOT be called done until its gates pass: `bash init.sh --self-check`, `bash scripts/smoke.sh`, `bash roster/build.sh --check`, plus the tests covering the touched area.
