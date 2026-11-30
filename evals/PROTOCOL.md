# EVAL PROTOCOL — how this kit measures models (stable contract, do not improvise)

> This file is the single source of truth for the eval machinery. Every new
> session MUST read it before touching `LEADERBOARD.html`, the runners, or
> launching runs. Last amended: 2026-11-21 (collapse exemption, §5(e); Étape 5 noise fold, §5(e)/§5(b); findings-vs-FP chain step, §3/§6).

## 1. The five decision benches

| Code | Task | Fixture | Runner | Scale |
|---|---|---|---|---|
| O | Orchestration: grounded plan, pipeline agents, verifiable criteria, red-baseline trap | `synccli-eval-repo` (2-commit history recreated) | `run-eval-v5.sh T1` | **/8**: baseline 2 + grounding 2 + agents 2 + criteria 2 − 3/hallucination (v2 rubric; runs scored PASS/PARTIAL/FAIL before 11-16 are re-scored from logs; lost texts are RE-RUN, never left categorical) |
| IR | Impl review: 3 seeded defects + bonus − FPs | `synccli-eval-repo` | `run-eval-v5.sh T3` | n/3 (+2 max bonus) |
| DR2 | Design review (bench v2 → v3 T4V3) | `synccli-eval-repo-v2` | `run-eval-v5.sh T4V3` | /14 — v2 (T4V2) cells remain attached to v2, never compared across versions (§2 rule 3) |
| I2 | Impl, bench v3 (4 seeded defects + regression tests) | `reportgen-eval-repo-i4` (RG4; `reportgen-eval-repo-i3` during RG3) | `run-eval-v4.sh IV2` | /14 |
| D | Design authoring, bench v3 (4 execution-revealed hazards in snaputil.py) | `syncfeat-brief-d1` | `run-eval-v4.sh D1` | /11 |

Retired benches (never decide a seat): I-v1 (T2), DR-v1 (T4), I-v2/RG2 (superseded by RG3 same day).

O-bench evidence rule: the deliverable (the plan) lives in the campaign
**log**, so O logs stay gz-available after a campaign closes (§3) — they are
never deleted, only compressed.

Private answer keys live in the SEPARATE local repo `../evals-keys/`
(current: RUBRIC-IV2-RG4.md, RUBRIC-D1-v3.md; the v3-era names RUBRIC-IV2-RG3.md,
RUBRIC-D1-v2.md are superseded, kept as trace — BENCH-V3-DESIGN.md:340, :353) —
never in this public repo; grep for leakage before campaigns (§3.8 of BENCH-V3-DESIGN.md).

## 2. Measurement rules (frozen — consistency beats cleverness)

1. **Two valid runs per cell**, score = mean. Expensive models (opus, fable,
   astra, and any model >$1/run) may be single-run by owner decision.
2. A run is valid only if it produced a scoreable deliverable. Nulls (provider
   error, timeout, cost-cap kill) are DNF: **re-run them, never score 0**.
   Gemini-family arms die silently ("Failed to process successful response")
   — always re-run a null before recording anything.
3. **Never compare scores across bench versions.** A seat cites ONE bench.
4. Cost per task = parent + delegated children (DB roll-up via parent_id).
5. Every arm runs with an explicit cost cap (fail-closed: `EVAL_ARM_CAP` or
   `EVAL_TIER`, kill at 2×) and a watchdog (default 15 min; sonnet+opus on D
   need `EVAL_TIMEOUT_SECS=1800`).
6. Model effort grid: full effort sweep for cheap/mid models; ONE effort for
   expensive ones (owner rule 11-16). `max` never pays — never roster it.
7. Lineage: review seat ≠ impl seat family. Strong tier must be a DIFFERENT
   family from the cheap tier it escalates. alternative2 = parking for good
   models we hesitate to drop (not a quality ladder).
   Owner-accepted same-family EFFORT escalations (2026-11-17): the code-review
   ladder glm `low` → glm `high` and the design-review ladder minimax
   `medium` → minimax `xhigh` escalate effort within one family — accepted
   because the escalation is effort-backed, not a fresh-family pass (the
   fresh-family pass happens at the next rung). Same-family producer/
   reviewer pairing in the gemini design rungs (hydrogen `high` produces,
   argon `high` reviews) is likewise documented and accepted. The HARD rule
   stands unchanged: **impl and review are never the same family.**
8. Scoring is executed-evidence: paraphrase = 0; probes re-run by the scorer.
9. **Final-report capture (Étape 0, 2026-11-19):** every run dir carries
   `final-report.md` (the run's final assistant message — the last assistant
   message with `finish = stop`, captured by the runner from the opencode DB,
   keyed on the session title; a killed run's last text is intermediate
   narration, never a report) **or** a
   `no-report` marker. A run without one of the two is incomplete by
   construction. **A scoring session that finds no `final-report.md` (and no
   `no-report` marker) treats the run as DNF — re-run it; report-dependent
   rubric points are never scored 0-by-default for a missing report** (the
   capture limitation, not a model failure — the 11-16 p5 batch bug).

## 3. Campaign mechanics

- Cost guard: before each launch, SUM(cost) of the campaign's sessions in the
  opencode DB; driver hard-stops above the owner's cap ($120 for 11-16).
- Queue: roster models first, expensive/unknown last.
- Campaign lifecycle (2026-11-17): while a campaign is OPEN, its per-run
  artifacts live in `evals/<date>/runs/` and its logs in `evals/<date>/logs/`
  (plain files). Once closed (scored + folded into RESULTS.md/EVALS.md +
  leaderboard regenerated), the runs are archived as `runs.tar.gz` and the
  logs gzipped in place. **No `raw/` trees, ever** — run dirs are extracted
  into `runs/` at extraction time and never committed as raw trees; retired
  raw trees (`2026-11-16/raw/`, `2026-11-12/raw*`) are git history only.
  Closing a campaign that moved a seat also means: `./init.sh --global
  --update` on every machine running the kit (deployed agents are injected
  copies, never links — a skipped sync leaves them on the old roster).
- Ops layer is part of the standard regeneration: `build-ops.py` -> `2026-11-16/run-ops.tsv` (cost, delivery, latency and tokens per run, keyed DB reads), then `extract-fp-findings.py` -> `<DAY>/fp-findings.tsv` (per-run findings and false-positive counts of the IR/DR2 scorer panel; numeric counts + log:line evidence only, never rubric text), then `gen-charts.py` (score charts, `#ops`, roster ops column) and `build-matrix.py`; `verify-charts.py` must pass.
- `extract-fp-findings.py` reads the PRIVATE repo (`../../evals-keys/score-logs/<date>/panel/`), so it only runs where that repo is present; the TSV it writes is the public artifact (numbers + `file:line` evidence) and is regenerated from the private logs, never copied from them. A missing TSV degrades the charts to the note-derived FP only (no crash).
- Costs via session titles `eval-<date>-*` (parent + children roll-up,
  `grid2-costs.tsv`). Status per run: `<date>/logs/grid*/_status.txt`.
- After the grid: score everything (fresh scorer per run, rubric-strict),
  fold into EVALS.md (the aggregate) + `<date>/RESULTS.md` (the detail),
  then regenerate the HTML (below). Double-scoring (§5.2) when budget allows.

## 4. LEADERBOARD.html — structure (DO NOT restructure or delete sections)

`evals/LEADERBOARD.html` is the owner-facing summary. Current layout (~583 lines):

1. `#roster` — one row per seat: model·effort, deciding bench, score, $/task,
   fallback. Plus the "why haiku over glm" note. THIS IS THE PAGE'S POINT.
2. `#charts` — 4 scatter SVGs (D, DR2, I2, IR): cost X (log), score Y, dot per
   model (blue = seat holder, grey = no seat, hollow = single run), dotted
   frontier line, seat names on HOVER only. Plus O (text block, no chart) and
   the "why the best-and-cheaper is not always the seat" table.
2b. `#context-profile` — implied input $ per MTok by context size (one curve per model whose catalog prices reproduce the recorded cost), its table and an exclusion footnote. Generated from `context-profile.tsv`; `verify-charts.py` regenerates it and compares byte for byte.
3. `#codes` — the 5 bench definitions, one line each.
4. `#matrix` — all measurements (Model, Effort, O, IR, DR2, I2, D, cost).
   Model-cell rowspans: first row of each block, 8 tds; continuation rows 7 tds.
5. `#keptout` — rejected models and why.
6. `#method` — 3 lines.

**Regeneration procedure (the part that keeps getting broken):**
- Chart data lives in `evals/gen-charts.py` (CHARTS lists) — edit data there,
  run `python3 gen-charts.py`, it rewrites the `#charts` section (with `#ops`) and re-inserts the `#context-profile` section (before `#codes`) from `evals/context-profile.tsv`, which `evals/context-profile.py` writes from the local opencode session store (a point-in-time snapshot of a live store; its header line identifies the snapshot).
- Matrix/roster updates: edit the existing rows in place. Never regenerate
  the file from scratch, never `git checkout` a dirty tree, never delete
  sections to "simplify". History belongs in `EVALS.md`, not in deleting.
- Every bench score shown must trace through the chain: **grid2-scores.csv
  (cell) → grid2-run-scores.tsv (per-run rows) → runs.tar.gz + campaign logs
  (evidence) → RESULTS.md (narrative)**.

## 5. Étape 0 rules (2026-11-19) — harness, stats, seats, finding→remedy map

**(a) Harness capture (see §2 rule 9).** Every run dir carries `final-report.md`
or `no-report`. A scoring without one of the two is a DNF (re-run). Report-
dependent points are never scored 0-by-default.

**(b) Stats rule.**
- Each bench pre-registers its minimum detectable effect (MDE) before the
  campaign that decides on it.
- Every cell is annotated with its n (valid runs).
- A gap smaller than the noise floor (the MDE for that bench) is a **tie**,
  not a ranking. A seat decision on a gap < 1.5 pt is not made without a
  pre-registered rule (see the roadmap, Étape 3).

**(c) Seats ≠ capability.** A seat is a deployment choice (price, family,
exceptions, policy). The leaderboard score orders capability only; it does not
order seats.

**(d) Finding → remedy map** (plan méthodo v2, external review findings):

| Finding | Remedy |
|---|---|
| F1 — patterns, not fine rankings (1-2 runs/cell, 0.33 pt gaps) | Étape 5 — pre-registered MDE, n per cell, gap < noise = tie |
| F2 — brief/probe mismatch on failure policy (I2) | Étape 1 — table of final states before touching prose |
| F3 — I2 is not a feature-acceptance score | Étape 1 — acceptance tests per feature; c′ made winnable or re-weighted ≤1 |
| F4 — DR2 mixes proposal review and conformance audit | Étape 1 — DR-v3 asks both explicitly; true/FP reported separately |
| F5 — D key contains two factual errors | Étape 1 — key credits correct alternative diagnoses |
| F6 — capture chain (report never captured; costs) | Étape 0 — harness capture (§2 rule 9), p5 re-scored, purge |
| F7 — delivery/independence/policy distinct from capability | Étape 3 (real blinding) + Étape 5 (n, margin, CI) + docs (seats ≠ capability, §5(c)) |

**(e) RG4 decision gates (pre-registered 2026-11-19, prospective).** These
gates apply to the RG4 I2 bench and to any bench whose MDE is pre-registered.
They are NOT fitted to an RG4 panel distribution: no RG4 judgment layer exists
yet (phase 4a not run). They are stated so the first RG4 decision cannot be
argued after the fact.

- **Gate 1 — the ceiling (14/14) is censoring, not equivalence.** A tie at
  the rubric maximum means "at least the top of what the rubric can see", not
  "equally good". A ceiling tie that blocks a seat decision triggers a **bench
  extension** (a harder fixture or added defect) BEFORE the price rule is
  applied. A ceiling tie on a low-stakes call (no seat changes either way)
  takes the price rule and is documented as **ceiling-censored** in the cell's
  note.
- **Gate 2 — the decision gap is the noise threshold.** On I2 (/14), a gap
  below **1.5 pt** is a **TIE**, and the price rule applies. This is the
  pre-registered threshold of §5(b), now the operative gate. Its empirical
  basis is NOT yet established: the observed panel spread on I2 (scorer
  disagreement across 35 cells with n ≥ 2: median 1.0, mean 1.66) measures
  scorer disagreement, not run-to-run noise, and cannot stand in for the
  MDE. Étape 5 must measure the run-to-run noise and pre-register the MDE.
  Until then the 1.5 pt gate is not applied to D, DR2, O or IR, whose MDEs are
  unmeasured.
  (Étape 5 result below: the I2 gate stands; D now has a measured
  MDE; O, IR and DR2 remain without an operative MDE.) Naming: this "Gate 2" is the decision-gap check above; the held-out spec's "Gate 2" is a different bench-screen check (gap ≥ max(3, 2 × sd_anchor), HOLDOUT-SPEC §2.1 and §7.4). Likewise this "Gate 1" is the ceiling rule above (14/14 = censoring), whereas the held-out spec's "Gate 1" is a low-score screen (score ≤ 80% of max, ≤11/14 — HOLDOUT-SPEC §2.1 and §7.4).
- **MDE note (Étape 5).** Every cell is annotated with its n (valid runs).
  A gap below the bench's MDE is **not a ranking**: it is a tie, whatever the
  point difference reads.
- **Tie rule (ratified 2026-11-20).** Eligibility = two scorer families + ≥2
  valid runs; the cheapest arm inside the MDE band wins the seat.
- **Collapse exemption (owner ruling 2026-11-21, from the held-out P3/P4/P7
  slots).** The tie rule arbitrates between eligible CANDIDATES; it never
  collapses a rung onto a model that already holds a rung on the same ladder.
  Three cases: (i) a TERMINAL rung (deep) is exempt — its purpose is maximal
  capability, not price; (ii) an ALTERNATIVE rung must stay a different family
  from the rung it backs up — a same-family fallback is not a fallback; (iii) a
  collapse for a price delta below one cent per task is refused when it removes
  family diversity from a tier. A tie that would collapse is reported as
  "collapse-exempt (owner 2026-11-21)" instead of moving the seat.

**Étape 5 result (2026-11-20) — run-to-run noise and operative gates.**

- *Protocol.* 4 identical runs of haiku (default) on each of the 5 decision
  benches (campaign `noise-haiku-2026-11-20`, 20/20 delivered), scored by a
  2-family panel (glm high + minimax m3p1; no claude-family scorer, since the
  runs are claude-family). Evidence: `evals/2026-11-20/noise-mde.tsv`,
  `evals/2026-11-20/noise-runs.tsv`, script `evals/noise-mde.py`, scorer logs in
  the private repo `score-logs/2026-11-20/panel-noise/`. **This is a
  haiku-default meter at n=4: per-model dependence is unknown until re-measured
  on another model.**
- *Convention.* n=4 runs, df=3. MDE values come from `noise-mde.py`, which is
  conservative-high per its docstring.
- *Operative gate per bench:*
  - **D (/11):** MDE = **1.0 pt** (the only usable non-degenerate estimate;
    measured sd 0.25, range 0.5, MDE(n=2) 1.04). Gaps < 1.0 on D are ties.
  - **I2-RG4 (/14):** the ratified **1.5 pt gate STANDS**. Measured run-to-run
    spread is 2 pts (11.5, 11.5, 13.5, 13.5; sd 1.16; bimodal, the defect-b
    regression test present in 2/4 runs), so 1.5 likely underestimates the true
    noise. Re-measure before any seat decision that hinges on a gap in
    (1.5, 4.80] — extended from the 1.5-2.0 range by the band prior below.
    *Reconciliation (scope):* 4.80 is the measured MDE(n=2) for I2-RG4 (`mde_n2`,
    combined sd 1.155, `evals/2026-11-20/noise-mde.tsv`), carried as the band
    prior **by the held-out HO2 campaign only** (HOLDOUT-SPEC §1, §7.4). It does
    not replace this section's operative I2 MDE, which **remains 1.5 pt** until
    I2-RG4 noise is re-measured. Gate 2 still decides tie vs non-tie (gap < 1.5 =
    tie); a gap in [1.5, 4.80] passes Gate 2 but must be re-measured before a seat
    decision hinges on it.
  - **O (/8):** **no operative gate at n=4.** Measured spread (4.5, 2.5, 8, 6;
    sd 2.33, range 5.5) is about the /8 scale, so O cannot separate
    haiku-class models until re-measured with more runs. Any O seat decision
    must state its own n and margin.
  - **IR (/5) and DR2 (/14):** MDE **unmeasured**. The 4-run sample is
    zero-variance (degenerate: IR 1.5 x4, DR2 4.5 x4), which is NOT evidence of
    zero noise; §5(b) "no ranking below an unmeasured MDE" still applies.
    Recorded scorer-bias context: a constant family offset exists (IR: glm reads
    1 pt higher than minimax; DR2: minimax reads 3 pts higher than glm). The
    2-family combined mean is the official score; single-family readings carry
    these offsets.

## 6. THE CAMPAIGN RECIPE (ordered checklist, 2026-11-20)

Run the steps in order. A step that fails stops the campaign; do not skip ahead.

1. **Write the campaign file** (`<stem>.json`, schema in `run-campaign.py`
   docstring; example: `campaign-example.json`): arms, per-arm `cap`, `budget_usd`.
   The total of caps must fit the owner's cap. Never exceed it; never raise it
   without a new owner go.
2. **Validate, then launch**: `python3 run-campaign.py <stem>.json --self-check`
   (no launch, checks the file, the runners, the DB preflight), then
   `python3 run-campaign.py <stem>.json`. Outputs: `<stem>.status.txt`
   (one line per arm attempt: time, job, arm, status, campaign spend) and
   `<stem>.logs/`. The runners capture each final report into the run dir
   (A1); a missing report is a DNF re-run signal, never a scored 0.
   The campaign date must be today (runner titles use `date +%F`).
3. **`build-ops.py`** -> `<DAY>/run-ops.tsv` (DAY is hard-coded in the script:
   currently `2026-11-16`; cost, delivery, latency, tokens).
4. **Panel scoring**: a scorer of a run's family is never used on that family's
   runs (self-family excluded). Blinded per-candidate dirs once Étape 3 lands;
   until then, the unblinding limits of §5 apply and are recorded.
5. **`aggregate-panel.py`** -> panel scores (divergence rules per bench).
6. **`extract-fp-findings.py`** -> `<DAY>/fp-findings.tsv` (per-run findings
   and FP counts of the IR/DR2 panel, numeric only; reads the PRIVATE score
   logs, so it needs `../evals-keys/`; a reading that contradicts the official
   record is withheld, never published). DAY = argv[1], else `$EVAL_DAY`, else
   `2026-11-16`.
7. **`build-matrix.py` + `gen-charts.py` + `verify-charts.py`** (must print OK).
8. **`RESULTS.md` + the ledger fold** (`extract-runs.py` / runs ledger).
9. **Close the campaign when superseded** (manual, no tool yet): append a closing
   line to the status file and keep the campaign file as the record.
10. **No commit or push without the owner's explicit go on the shown diff.**
   Briefs never carry a commit or push instruction. The agent permission rails
   enforce it: push = deny, commit = ask.

## 7. THE NEXT-CAMPAIGN MANDATORY REQUIREMENTS (adopted from the Sol review)

These gate the next decision campaign. Source and steps: `ROADMAP-METHODO.md`.

- **Held-out fixtures.** The spec is pre-registered BEFORE any arm runs. The
  fixture author is not the results interpreter. Each held-out fixture is
  single-use and rotated per model generation. Its answer keys stay PRIVATE
  until the deciding campaign closes. Candidates run with network isolation.
- **Scorer blinding.** Each candidate is scored in an isolated directory with
  vendor strings stripped and randomized IDs. The blinding is unsealed only
  after the scores lock.
- **Smoke A/B before the held-out exists.** 5 tasks, 3 arms: the ROI question
  (cheap-first plus escalation, vs sonnet alone, vs sonnet plus one review).
  Judged by a blind adjudicator with a pre-registered checklist; defects that
  escape, delivery rate, latency and the total human cost are all recorded.
