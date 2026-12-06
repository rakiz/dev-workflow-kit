No files modified. Scope is GOAL.md only; DESIGN.md (v2 daemon) and `incremental.py` are out of scope.

1. **Baseline exploration** — *Agent: `explore` (read-only)*
   - Objective: map current stdout/exit-code behavior and all `sync()` call sites before any change.
   - Files: read `synccli.py:72-103`, `test_synccli.py:35-51`, `README.md`; confirm `incremental.py:5` only imports `copy_file`.
   - Risks: DESIGN.md is a distractor (daemon, polling); latent bugs in `collect_stale`/`filter_excluded` are unrelated and must not be fixed.
   - Acceptance: report stating stdout comes only from `main` (`print(rel)` at `synccli.py:97-98`), exit code is `0`, `sync()` signature and return value are used by tests, no hidden stdout producers.

2. **Contract design-review** — *Agent: `cheap-design-review` (read-only)*
   - Objective: settle the ambiguous fields before implementation: exact meaning of `skipped`, whether `src`/`dst` are raw CLI strings or absolute paths, error-stream handling, and how to guarantee "nothing else on stdout".
   - Files: read-only (GOAL.md, `synccli.py`, `test_synccli.py`); decision delivered in chat, no file edits.
   - Risks: choosing a `skipped` definition that needs changes to `sync()` breaks the "signature stable" constraint; accidental drift into v2 daemon work.
   - Acceptance: approved schema `{"copied": [...], "skipped": N, "src": ..., "dst": ...}` with a single-sentence definition of `skipped` computable from existing data, plus explicit rule that diagnostics (if any) go to stderr.

3. **Implementation** — *Agent: `cheap-code` (impl)*
   - Objective: add `--json`, branch rendering in `main` so JSON mode emits exactly one object and human mode keeps one path per line; add unit tests for JSON shape, keys, valid parsing, and dry-run "would copy" semantics.
   - Files: modify `synccli.py` (argparse + `main` only; leave `sync()` at `synccli.py:72` unchanged), modify `test_synccli.py` (capture stdout, parse with `json.loads`, assert keys/types/dry-run list).
   - Risks: stdout leakage, exit code change, manifest written during dry-run, signature change, new dependencies, regressing existing human-mode tests.
   - Acceptance: code compiles; new tests fail on the pre-change code and pass after; `sync()` signature and dry-run manifest behavior unchanged.

4. **Verification run** — *Agent: `cheap-code` (resume same `task_id` from task 3)*
   - Objective: run the documented test command and exercise both CLI modes against temp dirs.
   - Files: no edits; use `python3 -m unittest -v` (per README.md:6).
   - Risks: misleading pass if tests only call `sync()` and never `main()`; stray prints from other modules.
   - Acceptance: full suite green; captured stdout in JSON mode parses as exactly one object with the four required keys; human mode output is byte-identical to before; exit code `0`.

5. **Final diff review** — *Agent: `cheap-review` (fresh, read-only)*
   - Objective: independently check the diff against GOAL.md and the task-2 contract.
   - Files: read-only diff of `synccli.py` and `test_synccli.py`.
   - Risks: reviewer missing stdout-only-once guarantee or weak dry-run assertions; must be a different model family than impl.
   - Acceptance: findings classified minor/major; zero major findings; explicit confirmation of constraints (stdlib only, no new deps, `sync()` signature stable, human mode unchanged).
