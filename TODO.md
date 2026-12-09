# TODO — dev-workflow-kit

Live roadmap for THIS repository (not a shipped template). The kit has been workflow-only since 0.10.0: it ships the workflow tooling and does not install itself into itself.

## Remaining v2.1 phases

See `docs/plans/workflow-v2.1.md` (the closed v2.1 plan).

- [ ] D — global-only.
- [ ] C — RULES routing: the FULL rules system, distinct from this repository's minimal `RULES.md`.
- [ ] E — bounded hygiene.
- [ ] B — fallbacks.

## Known follow-ups

- [ ] Vendor the 22-pattern leak list as a repo gate; it currently lives only in gitignored `scratch/phase_a_scrub.py`.
- [ ] Fix stale per-role narratives in `roster/MODELS.md` against `roster/models.json`.
- [ ] Reconsider `evals-keys` remote wiring after the 0.10.0 split.

## Release hygiene

- [x] `opencode.jsonc` is gitignored (W4), so `scripts/release.sh`'s clean-tree check passes.
