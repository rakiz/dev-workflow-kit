Group the report under three visible axes; each axis ends with an explicit `reviewed` / `not reviewed` statement (so absence of findings never hides an unreviewed axis):

**Contract coverage** — is the task actually covered (not just the nominal path)?

- Do the new tests each map to a use case or acceptance criterion (from the contract brief's acceptance criteria), and assert the actual behavior? A test that would pass even if the behavior regressed — vacuous assertion, tautology, coverage-warming — is a finding, as is a test that exists for its own sake.

**Correctness / compatibility / security**:
- Does the change break existing callers or hidden consumers?
- Correctness under stress: edge cases, failure and rollback paths.
- For a bug fix: red/green evidence in the report — a regression test that failed before and passes after (or a documented exception stating why the bug could not be reproduced at a reasonable boundary); silent absence = **major** finding.
- Safety rules (`workflow.rules`, e.g. `RULES.md`) respected, any violation explicitly marked (`RULE-DEVIATION`) with a reasonable reason — unflagged or unjustified violation = **major** finding.
- Vulnerability classes the touched code can actually hit — examples, not exhaustive, language-specific (check the relevant classes — state which were reviewed, not reviewed, or not applicable): memory (use-after-free, double free, out-of-bounds, integer overflow, uninitialized read), injection (SQL, command, format string, path traversal — untrusted data reaching an interpreter), trust boundaries (external data — file, network, argument, env — validated before use), concurrency (data race, TOCTOU, missing lock), secrets & crypto (hardcoded or logged secret, homegrown crypto, non-constant-time comparison on a secret), resource leaks (fd, memory, handle, unbounded loop or allocation). These per-class states sit inside the axis; the axis still closes with its own `reviewed` / `not reviewed` line.

**Conventions / scope**:
- Are the project's conventions respected (style, structure, .md companions if enabled)?
- Anything added beyond the task? (unrequested abstraction, unneeded dependency, dead code) — `unneeded` means not justified by the task (a reuse per the skill's ladder is not a finding)

**Verification bound** (the skill's §7 "Reviews" clause, reviewer side) — re-verification is bounded, not rebuilt:

- Re-run each claimed total ONCE against the commit, with the output redirected to a file; read only the summary and the failures, never the full output in context.
- Read the diff, the files it touches and their `.md` companions, and the contract. Anything outside that scope (a mutant run, a design or source re-read) needs a stated suspicion, named in the finding.
- You check the claims; you do not rebuild the context. The pre-commit hook owns the full gate run.

**Fact sheet** (when the brief carries a pre-verified fact sheet):

- If the brief carries a pre-verified fact sheet: judge the LOGIC; spot-check at most the named claims (≤3); never re-derive what the sheet cites — its artifacts are the proof; the spot-check budget of ≤3 named claims is the only sanctioned re-verification.
- A sheet fact that looks wrong is a finding against the sheet (reported, with file:line), not a license to re-derive everything.
- No fact sheet in the brief → the Verification bound applies as written (bounded self-verification).
