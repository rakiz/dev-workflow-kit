# Eval summary — moved to ai-model-bench

The eval corpus (methodology, harness, per-campaign results and raw run data) is no longer
in this kit. It lives in [rakiz/ai-model-bench](https://github.com/rakiz/ai-model-bench);
the rendered leaderboard is at https://rakiz.github.io/ai-model-bench/.

This file remains as the kit-side pointer. Roster seat decisions and their rationale stay in
[roster/MODELS.md](roster/MODELS.md), release-level roster changes in [CHANGELOG.md](CHANGELOG.md).
Paths written `ai-model-bench:<path>` refer to paths inside that repository's eval corpus
(e.g. `ai-model-bench:2026-11-16/RESULTS.md` for the bench-v3 matrix-completion campaign).

Bench-v3 task-code migration (from the historical summary, BENCH-V3-DESIGN.md §2.2,
2026-11-12). Older kit documents keep their original T-names, interpreted via:

- T1 = O (orchestration, fixture SYNC1)
- T2 = I-v1 (impl, fixture SYNC1)
- I-v2 = new (impl, fixture RG2 — bench v3)
- T3 = IR (impl-review, fixture SYNC1)
- T4 = DR-v1 (design-review, fixture SYNC1)
- T4v2 = DR-v2 (design-review, fixture SYNC2)
- D = new (design authoring, fixture D1 — bench v3)

Cross-bench policy: scores are never compared across versions of the same stage; each rung
decision cites the bench it was decided on. Scores come from a multi-family panel, with no
family scoring its own runs. For methodology, prices, cost formulas, per-model numbers and
the standing lessons from past campaigns, see the bench repository above.
