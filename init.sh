#!/usr/bin/env bash
# dev-workflow-kit — install into a target project, or update an existing
# install.
#
# Usage (flags may appear in any position):
#   1. Project mode, from the kit:     ./init.sh [--with-rules] [--companions=on|off] [--update] [--migrate] /path/to/target-project
#   2. Project mode, from the project: /path/to/dev-workflow-kit/init.sh [--with-rules] [--companions=on|off] [--update] [--migrate]
#   3. Global mode:                    ./init.sh [--update] [--migrate] --global
#   4. Migration preview:              ./init.sh --check [--global | /path/to/target-project]
#
# Default (install) behavior:
#   - agent/*.md and skill/: copied if absent; if present and identical to
#     the kit (workflow/agent/, workflow/skill/), no-op; if different
#     (local customization), NEVER overwritten — warning and skip.
#   - Model defaults: the kit's models.json is the single source of truth.
#     For each freshly copied agent, init.sh writes its `model:` frontmatter
#     line from models.json (plus a `variant:` reasoning-effort line when
#     models.json defines one for that agent, plus a `# Model family: <hint>.`
#     comment line right after the model line — the family derived from the
#     model id being written, via its family_hint mapping in models.json),
#     then (if the opencode CLI is available) checks the model is offered by
#     its provider and proposes a replacement menu otherwise. Warnings only —
#     this step can never fail the install. A replacement model picked
#     through the menu never gets a guessed variant: the step-A variant is
#     left untouched.
#   - dev-workflow.json, TODO.md, SPEC.md, INPROGRESS.md, CHANGELOG.md,
#     DESIGNS.md, CONVENTIONS.md: copied ONLY if they do not exist yet (never overwritten).
#     RULES.md: OPT-IN — copied with --with-rules, or via an interactive y/N
#     prompt when a TTY is available; otherwise skipped (copy
#     workflow/templates/RULES.md manually to opt in). CONVENTIONS.cpp.md,
#     CONVENTIONS.cpp23.md and CONVENTIONS.python.md stay opt-in by
#     manual copy only (no flag).
#     CONVENTIONS.md and RULES.md get
#     a --update baseline (their `## Project rules` prefix hash) in the lock
#     file when copied fresh or still identical.
#   - Companions setting: auto-detected on a FRESH dev-workflow.json copy
#     only (an existing one is never touched, in any mode); the target is
#     scanned for source files (.git/node_modules/vendor/dist/build/.opencode
#     excluded). Greenfield (<5 sources) or companions already in use ->
#     enabled; sources with no companion .md -> disable recommended (y/N-style
#     prompt with a TTY, default disable; disabled with a loud re-enable
#     notice without one). --companions=on|off skips detection and the prompt
#     (warning-only no-op with --global/--update). Every outcome echoes the
#     setting, why, and the lever to change it (edit dev-workflow.json —
#     the --companions flag only applies at first install).
#   - .git/hooks/pre-commit: installed if absent; if a different hook
#     exists, it is kept and the kit installs itself as
#     pre-commit.dev-workflow-kit (merge by hand).
#   - Lock file: .opencode/.dev-workflow-kit-lock.json records, for each
#     kit-managed file, the kit content last synced (body hash) and the
#     model/variant last injected. Written on every successful sync; commit
#     it. --update (below) reads it to tell untouched files from customized
#     ones.
#
# --update behavior (synchronizes an already-initialized project):
#   - KIT-MANAGED files only: agent/*.md, skill/dev-workflow/SKILL.md, the
#     pre-commit hook, the model:/variant: frontmatter defaults injected
#     from models.json, and the six kit-authored rule/convention files
#     CONVENTIONS.md, RULES.md, CONVENTIONS.cpp.md,
#     CONVENTIONS.cpp23.md, CONVENTIONS.python.md and CONVENTIONS.go.md
#     (see below).
#   - Project-state files (dev-workflow.json, TODO.md, SPEC.md,
#     INPROGRESS.md, CHANGELOG.md, DESIGNS.md) are NEVER touched by --update — not
#     created, not overwritten, not removed — whatever their state. They
#     are pure project-owned content with no kit default to converge
#     toward. --with-rules has no effect combined with --update (a warning
#     says so).
#   - The six rule/convention files follow the same lock-based "ours vs
#     theirs" contract as the agents — kept up to date while used
#     unmodified, frozen with a .dev-workflow-kit-new sibling the moment
#     they are edited — but are never CREATED by --update (an absent
#     RULES.md, CONVENTIONS.cpp.md, CONVENTIONS.cpp23.md,
#     CONVENTIONS.python.md or CONVENTIONS.go.md stays absent). CONVENTIONS.md
#     and RULES.md are compared and replaced only above their
#     `## Project rules` heading (the kit-managed prefix); project-specific
#     rules appended below it are 100% the project's — never touched,
#     never even considered when deciding whether the kit part was
#     customized. CONVENTIONS.cpp.md, CONVENTIONS.cpp23.md,
#     CONVENTIONS.python.md and CONVENTIONS.go.md are synced whole-file
#     (no user-append zone).
#   - A file whose body matches the lock's baseline (untouched since the
#     last sync) is auto-updated to the kit's current version; a locally
#     customized file is NEVER overwritten in project mode — the kit's current
#     version is parked next to it as <file>.dev-workflow-kit-new for a manual
#     merge (warning). Global mode overwrites it (see the --global bullets below).
#   - Model/variant defaults: the effective value is the overrides file
#     (dev-workflow-kit.overrides.json, next to the lock — personal model
#     choices, `{ "<agent>": { "model": ..., "variant": ... } }`) when it
#     names one, else models.json. A hand-set model:/variant: line (one that
#     differs from the lock's last kit-injected value, and is not the kit
#     default) is MIGRATED into the overrides file on first sight and
#     reported ("Migrated"). A value equal to the kit default is never
#     pinned: it only means the lock record is stale. The file is then
#     reconciled to the effective value whenever they differ (reported). A
#     kit default with no variant removes the variant: line on a model
#     migration. There is no "kept as-is" state for a hand-set value any more.
#   - Orphans: a lock key whose kit source is gone is removed only when the
#     lock proves kit origin: a deployed copy goes to a timestamped backup dir
#     under the lock's directory first, then is deleted ("Removed"); a key with
#     no file is pruned from the lock, its entry kept in lock-entries.jsonl
#     there ("Pruned"), or reported as not archived when no backup dir exists.
#     Out-of-pattern keys (traversal, absolute, newline) are pruned, no file
#     touched.
#   - Global mode (--global): a diverged roster body is overwritten with the
#     kit's copy, the previous file kept once as <file>.dev-workflow-kit-prev
#     (warned). A stale .dev-workflow-kit-new sibling is removed when the body
#     equals the kit again. A body equal to the kit with an out-of-date lock
#     baseline counts as current, and the baseline is refreshed.
#   - --global refuses (fail-closed, install and --update) while
#     roster/build.sh --check fails: run roster/build.sh, commit, re-run.
#   - --migrate (opt-in, P3 §3.6): with --update, classifies every managed
#     file into one of five lock×presence×customization states and applies the
#     state table: untouched → regenerate + re-baseline; customized → keep the
#     copy as a shadow (lock `customized: true`, `auto_sync: false`, nothing
#     overwrites it); convergent (edit == current kit body) → adopt +
#     re-baseline; missing → orphan report + backup/prune, never silently
#     recreated; new in kit → install + baseline. Unclassifiable states are
#     reported and skipped (fail-closed). Without --migrate the legacy sync
#     behavior is unchanged — the migration never runs by accident.
#   - --check: read-only classification report for every managed file
#     (state → action). Exit 1 when any file is unclassifiable; no writes.
#   - Never prompts: no TTY reads at all (the interactive availability menu
#     is install-time only) — CI-safe, exits 0 unless a hard precondition
#     fails (target not a git repo, never initialized, ...). --doctor is the
#     read-only drift report (exit 0 clean, 1 drift, 2 precondition).
#
# --global behavior (session roster into the opencode config directory):
#   - Installs the kit's global roster (roster/global-agent/*.md — the 17 session
#     agents, see roster/MODELS.md for the full 4-tier grid) into
#     ${OPENCODE_CONFIG_DIR:-$HOME/.config/opencode}/agent/ — the opencode
#     user-level agent directory. NOTE: no `.opencode/` level here, unlike
#     project mode — the config directory's `agent/` subdirectory IS the
#     agent directory. OPENCODE_CONFIG_DIR overrides the config directory
#     (created if absent).
#   - Takes NO target positional argument (clean error if one is given) and
#     has NO git-repo requirement (a config directory is not one). Nothing
#     project-specific is touched: no skill, no pre-commit hook, no
#     templates, no rule/convention files.
#   - Models are injected from models.json's "global" section through the
#     same machinery as project mode (step-A injection, step-B availability
#     menu). Project lookups of models.json are untouched.
#   - Lock file: ${OPENCODE_CONFIG_DIR:-$HOME/.config/opencode}/.dev-workflow-kit-lock.json
#     — same schema as the project lock (rel keys "agent/<name>.md"), a
#     separate file, so the two scopes sync independently.
#   - Shadowing warning: an inline `agent` entry of the same name in the
#     config directory's opencode.json(c) shadows the kit-managed file
#     (inline config wins over agent files). The kit detects it (a
#     string-aware JSONC->jq pass) and warns insistently, but NEVER edits
#     the jsonc — removing the inline entries is the user's manual
#     migration step (README, "Global roster").
#   - PREAUTH.md: roster/templates/PREAUTH.md is copied to
#     ${OPENCODE_CONFIG_DIR:-$HOME/.config/opencode}/PREAUTH.md ONLY when
#     absent; an existing file is kept (owner-managed), never overwritten.
#     It deliberately has NO lock key: --update/--migrate sync only
#     lock-tracked files, so the owner's edits are never auto-synced afterwards.
#     The copy-if-absent check is the sole mechanism (idempotent across runs);
#     --doctor reports presence as information, never as drift.
#   - Combinable with --update: the same lock-driven three-way sync as the
#     project agents, for the roster files only.

# print_help : the no-args document. Written for an LLM deciding what to
# run: complete flag semantics, update contract, install-time decisions,
# post-install steps and worked examples — plain text, no colors.
print_help() {
cat <<'EOF'
dev-workflow-kit — install the dev-workflow agents/skill/templates (project
mode) or the session-agent roster (global mode).
TWO MODES
1. Project mode — into a git repo: the dev-workflow skill, the pre-commit
   hook, and the templates (dev-workflow.json,
   TODO/SPEC/INPROGRESS/CHANGELOG/DESIGNS/CONVENTIONS.md). The project agents
   retired at P3; use --global for the session roster.
   From the kit:      ./init.sh [--flags] /path/to/target-project
   From the project:  /path/to/dev-workflow-kit/init.sh [--flags]
   (no target argument: the current directory is the target)
2. Global mode — the session roster (roster/global-agent/*.md) into
   ${OPENCODE_CONFIG_DIR:-$HOME/.config/opencode}/agent/. No git repo,
   no target argument.   ./init.sh [--update] --global

FLAGS
  --with-rules        Also install RULES.md (opt-in safety rules). Fresh
                      install only; asked y/N with a TTY, skipped in CI with a warning.
  --companions=on|off Force companions on/off in a FRESHLY COPIED
                      dev-workflow.json (first install only — an existing
                      one is never touched). Without it: auto-detected.
  --update            Sync an already-initialized target (see below).
  --migrate           With --update: apply the P3 §3.6 five-state migration
                      table (see MIGRATION below). Opt-in; without it the
                      legacy sync semantics are unchanged.
  --check             Read-only §3.6 classification report for the target
                      (--global or a target only; writes nothing). Exit 1
                      when any managed file is unclassifiable.
  --global            Global mode (see above).
  --doctor            Read-only drift report for the target (--global or a
                      target only; writes nothing). Exit 0 clean, 1 drift:
                      baselines, body vs kit, model/variant vs the effective
                      value, pending siblings, orphan keys, parked hook.
  --self-check        Read-only kit integrity audit, runs alone (no install):
                      every kit-side source path this script references
                      exists, and every lock REL key stays within the
                      project-side namespace ^(agent|skill|CONVENTIONS|RULES).
                      Lists the failures and exits non-zero on any.
  --only=COMP[,...]   Restrict the run to components:
                      workflow  : project core — pipeline agents, dev-workflow
                                  skill, hook, templates, dev-workflow.json
                                  (project mode default).
                      roster    : session agents, roster/global-agent/*.md
                                  (global mode default).
                      Without --only: workflow (project) / roster (global).

UPDATE (--update) SEMANTICS
  - Kit-managed files only, per the lock file: agents, the dev-workflow
    skill, the pre-commit hook, model/variant frontmatter from models.json,
    and the kit-authored rule/convention files. Lock:
    .opencode/.dev-workflow-kit-lock.json (<config-dir>/... with --global).
  - Never touches project-state files (dev-workflow.json, TODO.md, SPEC.md,
    INPROGRESS.md, CHANGELOG.md, DESIGNS.md); never overwrites a customized
    file (kit version parked as <file>.dev-workflow-kit-new); CI-safe, no prompt.
  - Personal model choices: dev-workflow-kit.overrides.json (next to the lock)
    wins over models.json. A hand-set model:/variant: line that differs from
    models.json is moved there on first sight (reported), not kept as frozen.
  - Orphans: a lock key the kit no longer ships is removed — its file copied
    to a timestamped dev-workflow-kit-backup/ dir next to the lock first — or
    pruned from the lock when no file is left. Only lock-proven files.
  - Respects installed components: the lock's "components" array limits
    a plain --update. Add a component with --update --only=workflow
    (installs it, adds it to the lock). Old locks (no field): all files.

MIGRATION (--update --migrate / --check), P3 §3.6
  - One state per managed file, from the lock key, the deployed file, the kit
    source and the recorded baseline hash. The comparison unit is the kit's
    own: _body_hash for agents/skills/commands, _rules_prefix_hash for
    CONVENTIONS.md/RULES.md with the `## Project rules` marker, _raw_hash
    otherwise. Every state is reported; nothing happens silently.
      untouched            body == recorded baseline → regenerate in place,
                           re-record the baseline (now served globally).
      convergent           body != baseline but == current kit body → adopt
                           (re-baseline; the user's edit converged upstream).
      customized           body differs from both → the customized copy WINS
                           (OD-7): kept as a shadow, lock marked
                           customized:true + auto_sync:false, removed from
                           the auto-sync set; --doctor reports the skew.
      missing              lock key, no deployed file → orphan: the lock
                           entry is backed up + the key pruned; no silent
                           recreation over a deliberate deletion.
      new in kit           kit file, no lock key → install + baseline.
      ambiguous            unclassifiable (e.g. a diverged file with no
                           baseline) → report + skip, no file touched;
                           exit non-zero (also under plain --check).
  - --check prints `key: state → action` for every managed file and writes
    nothing; it is the read-only preview of the same classifier.

FRESH INSTALL DECISIONS (an LLM may pre-answer, else defer to the user)
  - Companions on/off: auto-detected; decide with --companions=on|off.
  - RULES.md opt-in: pass --with-rules, or answer the y/N prompt.
  - Project mode requires a git repo.

AFTER INSTALL
  - Restart the opencode session to load the new agents/skill; customize
    dev-workflow.json (e.g. test command); commit the lock file.
  - Permission rails: the shipped agents hard-deny git push themselves
    (subagents never push); the orchestrator session is NOT covered — add
    the recommended block from README.md ("Permission rails") to your
    opencode.json(c): bash "*git push*": "ask" and "*git commit*": "ask".
    The kit never edits that file.

EXAMPLES
  ./init.sh /path/to/project                  # fresh project install
  ./init.sh --global                          # session roster
  ./init.sh --only=workflow /path/to/project  # selective install
  ./init.sh --update /path/to/project         # sync kit-managed files

MORE: README.md (usage, global roster) and roster/MODELS.md (roster rationale, 4-tier model grid).
EOF
}

# _lock_key_kind KEY : classify a lock key before ANY path is built from it.
# Prints agent | skill | command | rules | hook | none. Only a strict shape is a path:
#   agent/<name>.md          name = [A-Za-z0-9._-]+, no slash
#   skill/<dir>/.../<file>   segments = [A-Za-z0-9._-]+, at least two
#   command/<name>.md        core command (mode-dependent base, see COMMAND_DST_DIR)
#   CONVENTIONS*.md / RULES*.md  (kit-authored files at the target root)
#   hook/pre-commit          the git hook baseline — NOT a path under .opencode/
# "..", a leading "/", empty or extra separators, anything else -> none. A
# "none" key is never a path: --update prunes it from the lock, touches no file.
# Defined above self_check: the --self-check dispatch runs before the rest of
# the script is read top-down (bash has no hoisting).
_lock_key_kind() {
  local k="$1"
  [[ "$k" == *..* || "$k" == /* ]] && { echo none; return; }
  if [[ "$k" =~ ^agent/[A-Za-z0-9._-]+\.md$ ]]; then echo agent
  elif [[ "$k" =~ ^skill/[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)+$ ]]; then echo skill
  elif [[ "$k" =~ ^command/[A-Za-z0-9._-]+\.md$ ]]; then echo command
  elif [[ "$k" =~ ^(CONVENTIONS|RULES)[A-Za-z0-9._-]*\.md$ ]]; then echo rules
  elif [[ "$k" == hook/pre-commit ]]; then echo hook
  else echo none
  fi
}

# roster_build_check : run roster/build.sh --check (the generated roster
# artifacts match models.json). Output on stdout+stderr; non-zero on drift.
roster_build_check() {
  "$KIT_DIR/roster/build.sh" --check
}

# self_check : read-only integrity audit of the kit's own sources (--self-check
# flag). No install, no target, no writes, no jq/shasum requirement. Asserts:
#   1. every kit-side source path this script references exists — the pipeline
#      agents, the session roster, the dev-workflow skill, every template the
#      install/update paths name, the pre-commit hook, models.json, VERSION,
#      the roster generator;
#   2. every lock key shape in LOCK_KEY_MANIFEST (hand-maintained) stays inside
#      the lock namespace ^(agent|skill|command|CONVENTIONS|RULES). A new key
#      shape must be added to the manifest; an unlisted shape is NOT detected;
#   3. every lock key DERIVED from the kit tree (one per kit-shipped agent,
#      skill, command and rules file) classifies as a strict path via _lock_key_kind,
#      so a shipped file name the lock would refuse fails the check;
#   4. the generated roster artifacts match models.json (build.sh --check);
#   5. no retired name survives in the shipped text: RETIRED_NAME_PATTERNS is
#      generated from models.json (every `retired` entry and every OLD side of
#      the `renamed` map) and grep'd (-E) over the shipped surfaces — skills,
#      templates, commands, prompts, generated roster artifacts, README,
#      LEADERBOARD.html and scripts. Historical surfaces (CHANGELOG, docs/),
#      the maps themselves and init.sh are OUT of scope by file list, not by
#      whitelist. A hit fails unless RETIRED_NAME_WHITELIST exempts it
#      (`path:regex`, empty today);
#   6. the kit root holds only the allowed *.md (README, CHANGELOG and this
#      repo's own RULES.md, TODO.md and INPROGRESS.md — not the shipped
#      templates; the owner journal moved to gitignored scratch/ in P3).
# Lists every failure and exits 1; prints OK and exits 0 otherwise.
self_check() {
  local p tok errors=0 f rel
  local -a missing=() bad_keys=() kit_bad=() derived=()

  # 1. kit-side source paths
  local -a required=(
    "$KIT_DIR/workflow/skill/dev-workflow"
    "$KIT_DIR/workflow/skill/dev-workflow/SKILL.md"
    "$KIT_DIR/workflow/skill/scratch-workflow"
    "$KIT_DIR/workflow/skill/scratch-workflow/SKILL.md"
    "$KIT_DIR/roster/templates/PREAUTH.md"
    "$KIT_DIR/command/apprentice.md"
    "$KIT_DIR/roster/global-agent"
    "$KIT_DIR/workflow/templates/dev-workflow.json"
    "$KIT_DIR/workflow/templates/TODO.md"
    "$KIT_DIR/workflow/templates/SPEC.md"
    "$KIT_DIR/workflow/templates/INPROGRESS.md"
    "$KIT_DIR/workflow/templates/CHANGELOG.md"
    "$KIT_DIR/workflow/templates/DESIGNS.md"
    "$KIT_DIR/workflow/templates/CONVENTIONS.md"
    "$KIT_DIR/workflow/templates/RULES.md"
    "$KIT_DIR/workflow/templates/CONVENTIONS.cpp.md"
    "$KIT_DIR/workflow/templates/CONVENTIONS.cpp23.md"
    "$KIT_DIR/workflow/templates/CONVENTIONS.python.md"
    "$KIT_DIR/workflow/templates/CONVENTIONS.go.md"
    "$KIT_DIR/workflow/hooks/pre-commit.sh"
    "$KIT_DIR/roster/models.json"
    "$KIT_DIR/roster/build.sh"
    "$KIT_DIR/VERSION"
  )
  for p in "${required[@]}"; do
    [[ -e "$p" ]] || missing+=("$p (missing)")
  done
  # the roster copy loop globs the .md files: an empty directory would
  # silently install nothing. The project agents retired at P3; the global
  # roster is the only kit-shipped agent source now.
  local -a _mds
  _mds=("$KIT_DIR/roster/global-agent/"*.md)
  [[ -e "${_mds[0]}" ]] || missing+=("$KIT_DIR/roster/global-agent/*.md (no .md file)")

  # 2. REL lock-key namespace check (see function header): every shape in
  # LOCK_KEY_MANIFEST must stay inside the lock's namespace.
  for tok in "${LOCK_KEY_MANIFEST[@]}"; do
    [[ "$tok" =~ ^(agent|skill|command|CONVENTIONS|RULES) || "$tok" == hook/pre-commit ]] || bad_keys+=("$tok")
  done

  # 3. source-derived lock keys: every key the kit tree would produce must be a
  # strict path shape (the same classifier the update and doctor paths use).
  for f in "$KIT_DIR/roster/global-agent/"*.md "$KIT_DIR/workflow/agent/"*.md; do
    [[ -e "$f" ]] && derived+=("agent/$(basename "$f")")
  done
  derived+=("skill/dev-workflow/SKILL.md")
  derived+=("skill/scratch-workflow/SKILL.md")
  derived+=("command/apprentice.md")
  derived+=("${RULES_KEYS[@]}")
  for rel in "${derived[@]}"; do
    [[ "$(_lock_key_kind "$rel")" == none ]] && kit_bad+=("$rel")
  done

  # 4. the generated roster artifacts match models.json (fail-closed deploy
  # gate, §3.3): drift here would ship stale roster output.
  local roster_msg=""
  if ! roster_msg="$(roster_build_check 2>&1)"; then
    kit_bad+=("roster/build.sh --check: generated roster artifacts differ from models.json (run roster/build.sh)")
    while IFS= read -r _rl; do kit_bad+=("    $_rl"); done <<<"$roster_msg"
  fi

  # 5. retired names. Patterns are derived from models.json: every `retired`
  # entry plus every OLD side of the `renamed` map is a forbidden token in
  # shipped text (13 tokens today). Long tokens match as whole hyphen-safe
  # tokens; the five short generic tokens (impl, review, design-review,
  # explore, deep) are matched only in agent context (backticked,
  # `agent/<name>.md`, `@<name>`, `subagent_type: "<name>"`) because they are
  # ordinary English words / tier labels otherwise (plan §5A.3, OQ9).
  # A missing/unreadable map fails closed — never a silently empty scan.
  local -a RETIRED_NAME_PATTERNS=()
  local _maps="" _entry _tok _bt='`'
  if _maps="$(jq -r '.retired[]?, (.renamed | keys[]?)' "$KIT_DIR/roster/models.json" 2>/dev/null)"; then
    while IFS= read -r _entry; do
      [[ -z "$_entry" ]] && continue
      _tok="$_entry"
      case "$_tok" in
        impl|review|design-review|explore|deep)
          RETIRED_NAME_PATTERNS+=("${_bt}${_tok}${_bt}")
          RETIRED_NAME_PATTERNS+=("agent/${_tok}\\.md")
          RETIRED_NAME_PATTERNS+=("@${_tok}(\$|[^[:alnum:]_-])")
          RETIRED_NAME_PATTERNS+=("subagent_type: *\"?${_tok}(\$|[^[:alnum:]_-])")
          ;;
        *)
          RETIRED_NAME_PATTERNS+=("(^|[^[:alnum:]_-])${_tok}($|[^[:alnum:]_-])")
          ;;
      esac
    done <<< "$_maps"
  else
    kit_bad+=("retired-name scan: cannot read renamed/retired maps from roster/models.json")
  fi
  [[ ${#RETIRED_NAME_PATTERNS[@]} -gt 0 ]] || \
    kit_bad+=("retired-name scan: no patterns derived from roster/models.json (empty maps?)")
  # legacy token from the pre-P3 scan; not a rung name, but still forbidden.
  RETIRED_NAME_PATTERNS+=('(^|[^[:alnum:]_-])companions_exist($|[^[:alnum:]_-])')
  # path:regex exemptions for legal mentions (path relative to the kit root).
  # Empty: the legal-mention surfaces (CHANGELOG, docs/, TODO.md, the maps)
  # are outside the scan file list, so no whitelist entry is needed.
  local -a RETIRED_NAME_WHITELIST=()
  local -a scan=()
  local pat hitline exempt w wpath wre
  while IFS= read -r f; do scan+=("$f"); done < <(
    find "$KIT_DIR/workflow/skill" "$KIT_DIR/workflow/templates" \
         "$KIT_DIR/command" "$KIT_DIR/roster/templates" -type f 2>/dev/null
  )
  for f in \
    "$KIT_DIR/README.md" "$KIT_DIR/LEADERBOARD.html" \
    "$KIT_DIR/roster/MODELS.md" "$KIT_DIR/roster/injected-preview.md" \
    "$KIT_DIR/roster/build.sh" "$KIT_DIR/workflow/hooks/pre-commit.sh"; do
    [[ -e "$f" ]] && scan+=("$f")
  done
  for f in "$KIT_DIR/roster/fragments/"* "$KIT_DIR/scripts/"* \
           "$KIT_DIR/workflow/agent/"*.md "$KIT_DIR/roster/global-agent/"*.md; do
    [[ -e "$f" ]] && scan+=("$f")
  done
  # One combined grep per file (a grep per pattern per file would spawn
  # >1000 processes); classify each hit in-memory against the pattern list.
  local combined="" matched
  for pat in "${RETIRED_NAME_PATTERNS[@]}"; do
    combined+="${combined:+|}($pat)"
  done
  for f in ${scan[@]+"${scan[@]}"}; do
    rel="${f#"$KIT_DIR"/}"
    while IFS= read -r hitline; do
      [[ -z "$hitline" ]] && continue
      matched=""
      for pat in "${RETIRED_NAME_PATTERNS[@]}"; do
        if [[ "${hitline#*:}" =~ $pat ]]; then matched="$pat"; break; fi
      done
      [[ -z "$matched" ]] && continue
      exempt=0
      for w in ${RETIRED_NAME_WHITELIST[@]+"${RETIRED_NAME_WHITELIST[@]}"}; do
        wpath="${w%%:*}"; wre="${w#*:}"
        if [[ "$wpath" == "$rel" ]] && [[ "${hitline#*:}" =~ $wre ]]; then exempt=1; break; fi
      done
      [[ $exempt -eq 0 ]] && kit_bad+=("retired name matches /$matched/ at $rel:$hitline")
    done < <(grep -nE -- "$combined" "$f" 2>/dev/null)
  done

  # 6. root-level *.md: the kit root keeps only its tracked docs. The owner
  # journal moved to gitignored scratch/ in P3 (plan §5, D-A4).
  local -a root_allowed=(README.md CHANGELOG.md RULES.md TODO.md INPROGRESS.md) # RULES/TODO/INPROGRESS are this repo's own
  for f in "$KIT_DIR/"*.md; do
    [[ -e "$f" ]] || continue
    rel="$(basename "$f")"
    exempt=0
    for w in "${root_allowed[@]}"; do [[ "$rel" == "$w" ]] && exempt=1; done
    [[ $exempt -eq 1 ]] || kit_bad+=("root-level doc not allowed at the kit root: $rel (allowed: README.md, CHANGELOG.md, RULES.md, TODO.md, INPROGRESS.md)")
  done

  if [[ ${#missing[@]} -gt 0 || ${#bad_keys[@]} -gt 0 || ${#kit_bad[@]} -gt 0 ]]; then
    echo "init --self-check: FAILED" >&2
    for p in "${missing[@]}"; do echo "  missing kit source: $p" >&2; done
    for tok in "${bad_keys[@]}"; do
      echo "  lock REL key outside ^(agent|skill|command|CONVENTIONS|RULES) or hook/pre-commit: $tok" >&2
    done
    for tok in "${kit_bad[@]}"; do
      echo "  $tok" >&2
    done
    return 1
  fi
  echo "init --self-check: OK — every kit source path present; every lock key shape within ^(agent|skill|command|CONVENTIONS|RULES) or hook/pre-commit; every kit-derived lock key a strict path; roster artifacts in sync with models.json; no retired name in shipped text; kit-root docs within the allowed set"
  return 0
}

KIT_DIR="$(cd "$(dirname "$0")" && pwd)"

# The kit's model-binding source of truth (roster "who runs what"). One
# variable so the layout moves stay single-site.
MODELS_JSON="$KIT_DIR/roster/models.json"

# RULES_KEYS : the kit-authored rule/convention lock keys. update_rules_conventions
# iterates it, and LOCK_KEY_MANIFEST (below) lists it for --self-check.
RULES_KEYS=(CONVENTIONS.md RULES.md CONVENTIONS.cpp.md CONVENTIONS.cpp23.md CONVENTIONS.python.md CONVENTIONS.go.md)
# LOCK_KEY_MANIFEST : every lock REL key shape init.sh writes. --self-check
# checks each against the lock namespace. It is maintained by hand: a new
# lock key shape must be added here. The install paths that write agent/ and
# skill/ keys build them from the same shapes (agent/<name>.md, skill/...).
LOCK_KEY_MANIFEST=("agent/<name>.md" "skill/dev-workflow/SKILL.md" "skill/scratch-workflow/SKILL.md" "command/<name>.md" "hook/pre-commit" "${RULES_KEYS[@]}")

# INJECTED_KEYS : the frontmatter keys and comment lines init.sh injects from
# models.json. The STRIP side is derived from this list: _INJECTED_LINE_RE
# (its anchored ERE form) drives _bodies_equal, _body_hash and the --doctor
# body check. The INJECTOR (set_agent_model, _reconcile_agent_family, the
# install step-A calls) names the same keys as literals, because bash
# upsert calls read better inline — when a key is added, update both.
INJECTED_KEYS=("model:" "variant:" "# Model family:")
_INJECTED_LINE_RE=""
for _ik in "${INJECTED_KEYS[@]}"; do
  _INJECTED_LINE_RE+="${_INJECTED_LINE_RE:+|}^$_ik"
done

# No arguments: print the full help document (stdout) and exit 0 — never run
# an implicit install on the current directory by accident.
if [[ $# -eq 0 ]]; then
  print_help
  exit 0
fi

WITH_RULES=0
UPDATE=0
GLOBAL_MODE=0
NO_USAGE=0
SELF_CHECK=0
DOCTOR=0
MIGRATE=0
CHECK=0
COMPANIONS_FLAG=""
ONLY_GIVEN=0
ONLY_COMPONENTS=()
positionals=()
for arg in "$@"; do
  case "$arg" in
    --with-rules) WITH_RULES=1 ;;
    --update) UPDATE=1 ;;
    --global) GLOBAL_MODE=1 ;;
    --self-check) SELF_CHECK=1 ;;
    --doctor) DOCTOR=1 ;;
    --migrate) MIGRATE=1 ;;
    --check) CHECK=1 ;;
    --no-usage) NO_USAGE=1 ;;
    --companions=on) COMPANIONS_FLAG=on ;;
    --companions=off) COMPANIONS_FLAG=off ;;
    --companions=*)
      echo "init: --companions accepts on or off (got: '$arg')." >&2
      exit 1
      ;;
    --only=*)
      ONLY_GIVEN=1
      ONLY_COMPONENTS=()
      IFS=, read -r -a _only_raw <<<"${arg#--only=}"
      for _c in "${_only_raw[@]}"; do
        case "$_c" in
          workflow|roster) ONLY_COMPONENTS+=("$_c") ;;
          *)
            echo "init: --only accepts comma-separated workflow or roster (got: '$_c')." >&2
            exit 1
            ;;
        esac
      done
      [[ ${#ONLY_COMPONENTS[@]} -gt 0 ]] || { echo "init: --only needs at least one component (workflow, roster)." >&2; exit 1; }
      ;;
    -*)
      echo "Usage: $0 [--with-rules] [--companions=on|off] [--update] [--global] [--self-check] [--only=workflow,roster] [/path/to/target-project]" >&2
      exit 1
      ;;
    *) positionals+=("$arg") ;;
  esac
done
if [[ ${#positionals[@]} -gt 1 ]]; then
  echo "Usage: $0 [--with-rules] [--companions=on|off] [--update] [--global] [--only=workflow,roster] [/path/to/target-project]" >&2
  exit 1
fi

# --self-check: read-only kit integrity audit, runs ALONE (no install, no
# target, no other flags) — see self_check above.
if [[ $SELF_CHECK -eq 1 ]]; then
  if [[ ${#positionals[@]} -gt 0 || $WITH_RULES -ne 0 || $UPDATE -ne 0 \
        || $GLOBAL_MODE -ne 0 || $ONLY_GIVEN -ne 0 || $DOCTOR -ne 0 \
        || $MIGRATE -ne 0 || $CHECK -ne 0 || -n "$COMPANIONS_FLAG" ]]; then
    echo "init: --self-check runs alone — no other flags, no target." >&2
    exit 1
  fi
  self_check
  exit $?
fi

# --doctor: read-only drift report, runs alone apart from --global or a target.
if [[ $DOCTOR -eq 1 ]]; then
  if [[ $WITH_RULES -ne 0 || $UPDATE -ne 0 || $SELF_CHECK -ne 0 \
        || $ONLY_GIVEN -ne 0 || $MIGRATE -ne 0 || $CHECK -ne 0 \
        || -n "$COMPANIONS_FLAG" ]]; then
    echo "init: --doctor is read-only and runs alone — only --global or a target." >&2
    exit 1
  fi
fi

# --check: read-only migration classification, like --doctor but with the
# five-state table. It runs alone apart from --global or a target.
if [[ $CHECK -eq 1 ]]; then
  if [[ $WITH_RULES -ne 0 || $UPDATE -ne 0 || $SELF_CHECK -ne 0 || $DOCTOR -ne 0 \
        || $MIGRATE -ne 0 || $ONLY_GIVEN -ne 0 || $NO_USAGE -ne 0 \
        || -n "$COMPANIONS_FLAG" ]]; then
    echo "init: --check is read-only and runs alone — only --global or a target." >&2
    exit 1
  fi
fi

# --migrate is an --update modifier, never a fresh-install behavior: the
# state table only runs where baselines and deployed files are compared.
if [[ $MIGRATE -eq 1 && $UPDATE -ne 1 ]]; then
  echo "init: --migrate requires --update (it classifies an existing install)." >&2
  exit 1
fi

# --global is exclusive with the project mode in a single run: it takes no
# target positional (its target is the opencode config directory).
if [[ $GLOBAL_MODE -eq 1 && ${#positionals[@]} -gt 0 ]]; then
  echo "init: --global installs the session roster into the opencode config directory and takes no target argument." >&2
  exit 1
fi

# --global deploys the roster: refuse while the generated roster artifacts are
# stale against roster/models.json (fail-closed, §3.3). --doctor reports the
# same drift instead of refusing.
if [[ $GLOBAL_MODE -eq 1 && $DOCTOR -eq 0 && $SELF_CHECK -eq 0 && $CHECK -eq 0 ]]; then
  if ! _roster_msg="$(roster_build_check 2>&1)"; then
    printf '%s\n' "$_roster_msg" >&2
    echo "init: --global refused — the roster output is stale against roster/models.json. Fix: run roster/build.sh, commit the result, then re-run this command." >&2
    exit 1
  fi
fi

# Component selection vs mode: workflow is the project-mode component,
# roster is the global-mode component. Deduplicate the list so the lock's
# components array stays clean.
if [[ $ONLY_GIVEN -eq 1 ]]; then
  ONLY_DEDUPED=()
  for _c in "${ONLY_COMPONENTS[@]}"; do
    [[ " ${ONLY_DEDUPED[*]} " == *" $_c "* ]] || ONLY_DEDUPED+=("$_c")
  done
  ONLY_COMPONENTS=("${ONLY_DEDUPED[@]}")
  if [[ $GLOBAL_MODE -eq 1 ]]; then
    for _c in "${ONLY_COMPONENTS[@]}"; do
      [[ "$_c" == "roster" ]] || { echo "init: --only=$_c is not valid with --global (global mode installs the 'roster' component only)." >&2; exit 1; }
    done
  else
    for _c in "${ONLY_COMPONENTS[@]}"; do
      [[ "$_c" != "roster" ]] || { echo "init: --only=roster is only valid with --global (the session roster installs into the opencode config directory)." >&2; exit 1; }
    done
  fi
else
  # Default selection = exactly the pre---only behavior: project mode
  # installs the workflow component, global mode the roster.
  if [[ $GLOBAL_MODE -eq 1 ]]; then ONLY_COMPONENTS=("roster"); else ONLY_COMPONENTS=("workflow"); fi
fi

# Which components are in play for this run (used by both the install and
# the --update paths to gate their steps).
HAS_WF=0; HAS_ROSTER=0
for _c in "${ONLY_COMPONENTS[@]}"; do
  case "$_c" in
    workflow) HAS_WF=1 ;;
    roster)   HAS_ROSTER=1 ;;
  esac
done

if [[ $GLOBAL_MODE -eq 1 ]]; then
  TARGET="${OPENCODE_CONFIG_DIR:-$HOME/.config/opencode}"
  # --doctor/--check are read-only: they never create the config directory.
  [[ $DOCTOR -eq 1 || $CHECK -eq 1 ]] || mkdir -p "$TARGET" 2>/dev/null || { echo "init: cannot create the opencode config directory: '$TARGET'" >&2; exit 1; }
  TARGET="$(cd "$TARGET" 2>/dev/null && pwd)" || { echo "init: opencode config directory not accessible: '${OPENCODE_CONFIG_DIR:-$HOME/.config/opencode}'" >&2; exit 1; }
else
  TARGET="${positionals[0]:-$PWD}"
  TARGET="$(cd "$TARGET" 2>/dev/null && pwd)" || { echo "init: target directory not accessible: '${positionals[0]:-}'" >&2; exit 1; }
  # Project mode only: a config directory is not a git repo, and must not
  # be required to be one.
  if ! git -C "$TARGET" rev-parse --git-dir >/dev/null 2>&1; then
    echo "init: '$TARGET' is not a git repo (run 'git init' first)." >&2
    exit 1
  fi
fi

copied=()
skipped=()
warnings=()
fresh_agents=()
updated_body=()
updated_model=()
up_to_date=()
manual_merge=()
migrated=()
DOCTOR_DRIFT=()
DOCTOR_INFO=()
removed_orphans=()
pruned_keys=()
pruned_siblings=()
MIGRATION_REPORT=()
MIGRATION_AMBIGUOUS=0
BACKUP_DIR=""

# Kit version: the VERSION file at the kit root is the single source of truth
# (release gesture: bump it together with the git tag — README, "Releasing").
# No git-describe fallback: the kit can be copied without .git. Read once,
# whitespace-trimmed, characters restricted to what a version can contain
# (safe to embed in the lock's JSON); missing/empty/unexpected content ->
# empty KIT_VERSION + warning, non-fatal — same degradation philosophy as the
# lock's jq/shasum, echoes then read "unknown version".
KIT_VERSION=""
if [[ -f "$KIT_DIR/VERSION" ]]; then
  _kv_line=""
  read -r _kv_line < "$KIT_DIR/VERSION" 2>/dev/null || true
  _kv_line="${_kv_line//[[:space:]]/}"
  if [[ "$_kv_line" =~ ^[0-9A-Za-z._-]+$ ]]; then
    KIT_VERSION="$_kv_line"
  fi
fi
[[ -n "$KIT_VERSION" ]] || warnings+=("kit VERSION file missing, empty or malformed ($KIT_DIR/VERSION) — this run reports an unknown version")

# _version_gt A B : true (exit 0) when A is a strictly greater dotted version
# than B. Compares dot-separated numeric components (a non-numeric component
# falls back to a string compare). Used to tell a lock recorded AHEAD of the
# kit — the deployed config was synced to unreleased kit work stamped with a
# higher number than the last delivered VERSION — from the ordinary
# "kit ahead of the project" case, so the version line stays honest.
_version_gt() {
  local a="$1" b="$2"
  [[ "$a" == "$b" ]] && return 1
  local IFS='.'
  local -a av bv
  av=($a); bv=($b)
  local i x y
  for ((i = 0; i < ${#av[@]} || i < ${#bv[@]}; i++)); do
    x="${av[i]:-0}"; y="${bv[i]:-0}"
    if [[ "$x" =~ ^[0-9]+$ && "$y" =~ ^[0-9]+$ ]]; then
      ((10#$x > 10#$y)) && return 0
      ((10#$x < 10#$y)) && return 1
    else
      [[ "$x" > "$y" ]] && return 0
      [[ "$x" < "$y" ]] && return 1
    fi
  done
  return 1
}

# Agent source/destination and lock path per mode: in global mode the
# destination IS the opencode config directory (agents land directly in
# $TARGET/agent/, no .opencode/ level) and the lock file sits at its root;
# project mode keeps .opencode/agent/ and .opencode/.dev-workflow-kit-lock.json.
if [[ $GLOBAL_MODE -eq 1 ]]; then
  AGENT_SRC_DIR="$KIT_DIR/roster/global-agent"
  AGENT_DST_DIR="$TARGET/agent"
  COMMAND_DST_DIR="$TARGET/command"
  LOCK_FILE="$TARGET/.dev-workflow-kit-lock.json"
else
  AGENT_SRC_DIR="$KIT_DIR/workflow/agent"
  AGENT_DST_DIR="$TARGET/.opencode/agent"
  COMMAND_DST_DIR="$TARGET/.opencode/command"
  LOCK_FILE="$TARGET/.opencode/.dev-workflow-kit-lock.json"
fi
# Core commands (currently /apprentice): the same mode split as agents, but
# never part of the opt-in usage component. Tracked by command/<name>.md keys.
COMMAND_SRC_DIR="$KIT_DIR/command"
# Overrides file: next to the lock (global: the config directory). OVERRIDES_OK
# drops to 0 when the file exists but is not a JSON object — then nothing is
# read, migrated, written or reconciled until it is fixed.
OVERRIDES_FILE="$(dirname "$LOCK_FILE")/dev-workflow-kit.overrides.json"
# A symlinked .opencode would send every write and the lock through the link,
# outside the project: refuse the whole run before anything is touched. Doctor
# only reads, so it is not refused.
if [[ $GLOBAL_MODE -eq 0 && $DOCTOR -eq 0 && $CHECK -eq 0 && -L "$TARGET/.opencode" ]]; then
  echo "init: refusing to install/update: $TARGET/.opencode is a symlink — remove it or make it a real directory" >&2
  exit 1
fi
OVERRIDES_OK=1
if [[ -f "$OVERRIDES_FILE" ]] && command -v jq >/dev/null 2>&1 \
   && ! jq -e 'type == "object"' "$OVERRIDES_FILE" >/dev/null 2>&1; then
  OVERRIDES_OK=0
  warnings+=("overrides file ${OVERRIDES_FILE#$TARGET/} is not a JSON object — ignored; no --update'd agent model is reconciled until it is fixed")
fi

# --with-rules is project-mode-only; say so early rather than silently
# ignoring it in a global run.
if [[ $WITH_RULES -eq 1 && $GLOBAL_MODE -eq 1 ]]; then
  warnings+=("--with-rules has no effect with --global: the opencode config directory has no RULES.md")
elif [[ $WITH_RULES -eq 1 && $UPDATE -eq 1 ]]; then
  warnings+=("--with-rules has no effect with --update: a missing RULES.md is never created in update mode (an existing one is synced either way)")
fi

# --companions is project-mode install-only, like --with-rules: say so early
# rather than silently ignoring it.
if [[ -n $COMPANIONS_FLAG && $GLOBAL_MODE -eq 1 ]]; then
  warnings+=("--companions=$COMPANIONS_FLAG has no effect with --global: the session roster has no dev-workflow.json")
elif [[ -n $COMPANIONS_FLAG && $UPDATE -eq 1 ]]; then
  warnings+=("--companions=$COMPANIONS_FLAG has no effect with --update: dev-workflow.json is never created or changed in update mode")
fi

# _bodies_equal FILE_A FILE_B : compare two files ignoring their `model:`,
# `variant:` and `# Model family:` lines — the shared normalization for every
# kit-vs-target comparison (copy_sync, lock recording, --update). The family
# comment line is stripped like the frontmatter keys because init.sh injects
# it from models.json: installed agents legitimately differ from the kit
# sources on those lines only.
_bodies_equal() {
  diff <(grep -vE "$_INJECTED_LINE_RE" "$1") <(grep -vE "$_INJECTED_LINE_RE" "$2") >/dev/null 2>&1
}

# copy_sync SRC DST LABEL : copy if absent; if present and identical to the
# kit, no-op; if present and different, NEVER overwrite (a local
# customization would be destroyed) — warn and skip. The `model:` and
# `variant:` lines and the `# Model family:` comment line are ignored when
# comparing: init.sh injects them from models.json, so installed agents
# legitimately differ from the kit sources on those lines only.
copy_sync() {
  local src="$1" dst="$2" label="$3"
  if [[ -f "$dst" ]] && ! cmp -s "$src" "$dst"; then
    if _bodies_equal "$src" "$dst"; then
      skipped+=("$label (identical)")
    else
      warnings+=("$label differs from the kit version: local customization detected, not overwritten — delete the local file or compare it manually to take the kit update")
    fi
  elif [[ -f "$dst" ]]; then
    skipped+=("$label (identical)")
  else
    if _path_has_symlink "$TARGET" "$dst"; then
      warnings+=("$label: path traverses a symlink; not written, no file touched")
      return
    fi
    mkdir -p "$(dirname "$dst")"
    cp "$src" "$dst"
    copied+=("$label")
  fi
}

# copy_if_absent SRC DST LABEL : never touch an existing file (project-owned)
copy_if_absent() {
  local src="$1" dst="$2" label="$3"
  if [[ -f "$dst" ]]; then
    skipped+=("$label (already exists, kept)")
  else
    if _path_has_symlink "$TARGET" "$dst"; then
      warnings+=("$label: path traverses a symlink; not written, no file touched")
      return
    fi
    mkdir -p "$(dirname "$dst")"
    cp "$src" "$dst"
    copied+=("$label")
  fi
}

# preauth_install : install the standing pre-authorizations template on a
# FRESH global install only. Copy-if-absent, never overwrite: the file becomes
# owner-managed after the first copy. No lock key (see the --global header):
# --update/--migrate sync only lock-tracked files, so no later run auto-syncs
# or stomps the owner's edits; this absent-check is the sole mechanism and is
# idempotent across repeated --global runs.
preauth_install() {
  local src="$KIT_DIR/roster/templates/PREAUTH.md" dst="$TARGET/PREAUTH.md"
  if [[ ! -f "$src" ]]; then
    warnings+=("PREAUTH.md: kit source ${src#$KIT_DIR/} missing — not installed")
    return 0
  fi
  if [[ -f "$dst" ]]; then
    skipped+=("PREAUTH.md kept (owner-managed)")
    return 0
  fi
  if _path_has_symlink "$TARGET" "$dst"; then
    warnings+=("PREAUTH.md: path traverses a symlink; not written, no file touched")
    return 0
  fi
  mkdir -p "$(dirname "$dst")"
  if cp "$src" "$dst"; then
    copied+=("PREAUTH.md installed")
  else
    warnings+=("PREAUTH.md: could not copy ${src#$KIT_DIR/} to ${dst#$TARGET/}")
  fi
}

# --- Companions auto-detection (install-time, fresh dev-workflow.json only) --
# At kit install, decide whether the companions feature should start enabled
# or disabled in the FRESHLY COPIED dev-workflow.json. An existing
# dev-workflow.json is project-owned and never touched (the whole step is
# skipped). Decision table:
#   fewer than 5 source files found (greenfield)   -> keep enabled
#   sources found, >=1 same-named .md sibling      -> keep enabled (in use)
#   sources found, no companion (TTY available)    -> prompt, default disable
#   sources found, no companion (no TTY)           -> disable + loud notice
# Scanned: files with a common source extension under the target, excluding
# .git/, node_modules/, vendor/, dist/, build/, .opencode/. Like the lock
# file, this step only degrades to warnings — it can never fail the install.

# companions_scan TARGET : set COMPANIONS_SOURCES (source-file count) and
# COMPANIONS_PAIRS (count of those files having a same-named .md sibling,
# same folder). Read-only.
companions_scan() {
  COMPANIONS_SOURCES=0
  COMPANIONS_PAIRS=0
  local f base
  while IFS= read -r -d '' f; do
    COMPANIONS_SOURCES=$((COMPANIONS_SOURCES + 1))
    base="${f%.*}"
    [[ -f "$base.md" ]] && COMPANIONS_PAIRS=$((COMPANIONS_PAIRS + 1))
  done < <(find "$1" \
      \( -name .git -o -name node_modules -o -name vendor -o -name dist -o -name build -o -name .opencode \) -prune -o \
      -type f \( -name '*.c' -o -name '*.cc' -o -name '*.cpp' -o -name '*.cxx' -o -name '*.h' -o -name '*.hh' \
                 -o -name '*.hpp' -o -name '*.ts' -o -name '*.tsx' -o -name '*.js' -o -name '*.jsx' -o -name '*.mjs' \
                 -o -name '*.py' -o -name '*.go' -o -name '*.rs' -o -name '*.java' -o -name '*.rb' -o -name '*.php' \
                 -o -name '*.swift' -o -name '*.kt' -o -name '*.kts' -o -name '*.scala' -o -name '*.cs' \
                 -o -name '*.m' -o -name '*.mm' -o -name '*.lua' -o -name '*.dart' -o -name '*.sql' \
                 -o -name '*.sh' -o -name '*.bash' -o -name '*.zsh' \) -print0 2>/dev/null)
}

# companions_decide : apply the decision table to the scan results and set
# COMPANIONS_ENABLE=1|0. Pure decision + info lines / prompt; the file
# change itself happens in companions_set_off, after the template copy.
companions_decide() {
  COMPANIONS_ENABLE=1
  if (( COMPANIONS_SOURCES < 5 )); then
    echo "  = companions: enabled — greenfield default ($COMPANIONS_SOURCES source file(s) found)"
    echo '    change: edit "companions": { "enabled": false } in dev-workflow.json (the --companions flag only applies at first install)'
  elif (( COMPANIONS_PAIRS > 0 )); then
    echo "  = companions: enabled — $COMPANIONS_PAIRS companion(s) detected next to existing sources"
    echo '    change: edit "companions": { "enabled": false } in dev-workflow.json (the --companions flag only applies at first install)'
  elif [[ -t 0 ]]; then
    echo "Existing codebase detected: $COMPANIONS_SOURCES source files, none with a companion .md."
    local ans
    read -r -p "Disable the companions feature? Recommended for a pre-existing repo — companions are a greenfield tool. [Y/n] " ans
    case "$ans" in
      n|N|no|No|NO)
        echo "  = companions: enabled — user choice"
        echo '    change: edit "companions": { "enabled": false } in dev-workflow.json (the --companions flag only applies at first install)'
        ;;
      *) COMPANIONS_ENABLE=0 ;;
    esac
  else
    COMPANIONS_ENABLE=0
  fi
  return 0
}

# companions_set_off FILE : set .companions.enabled=false. jq first; when jq
# is absent, a sed fallback on the template's exact
# `"companions": { "enabled": true }` line. The result is parse-verified
# (jq, else python3) and only then moved over FILE; on any failure FILE is
# left untouched (the template, enabled: true) — never a broken JSON. The
# caller warns.
companions_set_off() {
  local file="$1" tmp
  tmp="$(mktemp)" || return 1
  if command -v jq >/dev/null 2>&1; then
    jq '.companions.enabled = false' "$file" > "$tmp" 2>/dev/null \
      || { rm -f "$tmp"; return 1; }
  else
    sed 's/"companions": { "enabled": true }/"companions": { "enabled": false }/' "$file" > "$tmp" 2>/dev/null \
      || { rm -f "$tmp"; return 1; }
    grep -q '"companions": { "enabled": false }' "$tmp" || { rm -f "$tmp"; return 1; }
    if command -v python3 >/dev/null 2>&1; then
      python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$tmp" >/dev/null 2>&1 \
        || { rm -f "$tmp"; return 1; }
    fi
  fi
  mv "$tmp" "$file" || { rm -f "$tmp"; return 1; }
  return 0
}

# _upsert_fm_key FILE KEY VALUE [AFTER_KEY] : replace the `KEY:` frontmatter
# line, or insert one after the `AFTER_KEY:` line if given (when AFTER_KEY is
# absent, after the opening `---`). Re-running is safe: an existing key is
# replaced, never duplicated.
_upsert_fm_key() {
  local file="$1" key="$2" value="$3" after="${4:-}" tmp
  tmp="$(mktemp)" || return 1
  if grep -q "^${key}:" "$file"; then
    awk -v k="$key:" -v line="$key: $value" '!d && index($0, k) == 1 { print line; d=1; next } { print }' "$file" > "$tmp" || { rm -f "$tmp"; return 1; }
  elif [[ -n "$after" ]] && grep -q "^${after}:" "$file"; then
    awk -v a="$after:" -v line="$key: $value" '!d && index($0, a) == 1 { print; print line; d=1; next } { print }' "$file" > "$tmp" || { rm -f "$tmp"; return 1; }
  else
    awk -v line="$key: $value" '!d && /^---[[:space:]]*$/ { print; print line; d=1; next } { print }' "$file" > "$tmp" || { rm -f "$tmp"; return 1; }
  fi
  mv "$tmp" "$file"
}

# set_agent_model FILE MODEL [VARIANT] [FAMILY] : upsert the `model:`
# frontmatter line, then — only when VARIANT is non-empty — upsert a
# `variant:` line right after it (reasoning effort, for models that support
# it), then reconcile the `# Model family:` comment line right after the
# `model:` line: a non-empty FAMILY (the family derived from MODEL via
# _family_for_model) is upserted; an EMPTY FAMILY — a model whose family is
# unknown — REMOVES any existing line, so a stale header never survives a
# model swap. An empty VARIANT never touches any existing `variant:` line: a
# replacement model picked by the user gets no guessed effort. The family
# line is always kit-managed (never user-customized): every run re-derives
# it from the model in effect and replaces whatever it said.
set_agent_model() {
  local file="$1" model="$2" variant="${3:-}" family="${4:-}"
  _upsert_fm_key "$file" "model" "$model" || return 1
  if [[ -n "$variant" ]]; then
    _upsert_fm_key "$file" "variant" "$variant" "model" || return 1
  fi
  if [[ -n "$family" ]]; then
    _upsert_fm_key "$file" "# Model family" "$family." "model" || return 1
  else
    _remove_fm_line "$file" "# Model family" || return 1
  fi
}

# --- Usage component (global mode, opt-in) -----------------------------------
# The recorder plugin, the /dwk command and the stats script (plan §3.8). Not
# lock keys: their own files under the config directory, a `usage_enabled`
# flag in the lock, and the path shapes are fixed here, not derived from input.
# Only /dwk has placeholders (see _dwk_render). /apprentice is a CORE command
# tracked by the lock and installed independently of this component (below).
# USAGE_FILES: "source-relative|destination-relative under the config dir".
USAGE_FILES=(
  "plugin/dwk-usage.js|plugin/dwk-usage.js"
  "command/dwk.md|command/dwk.md"
  "dwk/stats.mjs|dwk/stats.mjs"
)

# usage_lock_flag VALUE : record usage_enabled (true|false) in the lock.
usage_lock_flag() {
  [[ $LOCK_OK -eq 1 && -f "$LOCK_FILE" ]] || return 0
  local tmp; tmp="$(mktemp)" || return 0
  if jq --argjson v "$1" '.usage_enabled = $v' "$LOCK_FILE" > "$tmp" 2>/dev/null && mv "$tmp" "$LOCK_FILE"; then
    LOCK_WRITTEN=1
  else
    rm -f "$tmp"; warnings+=("could not record the usage choice in the lock file")
  fi
}

# _sed_escape_repl TEXT : print TEXT escaped for use as the replacement part of
# a `s|...|...|` sed command — backslash, the `|` delimiter and `&` (the
# matched text) are backslash-escaped, so a path containing them stays literal.
_sed_escape_repl() {
  printf '%s' "$1" | sed -e 's/[\\|&]/\\&/g'
}

# _dwk_render SRC : print the /dwk command file SRC with its two placeholders
# filled in: $DWK_STATS -> the INSTALLED stats copy, $DWK_MODELS -> the kit's
# models.json. Shared by usage_install (writes the result) and run_doctor
# (compares it), so both sides render identically. Values go through
# _sed_escape_repl.
_dwk_render() {
  sed -e "s|\\\$DWK_STATS|$(_sed_escape_repl "$TARGET/dwk/stats.mjs")|g" \
      -e "s|\\\$DWK_MODELS|$(_sed_escape_repl "$KIT_DIR/roster/models.json")|g" "$1"
}

# usage_install : copy the usage files into the config directory (install and
# --update). The /dwk command gets the installed stats path and the kit's
# models.json path written in (see _dwk_render), so it does not depend on an
# environment variable.
usage_install() {
  local pair src rel dst
  for pair in "${USAGE_FILES[@]}"; do
    src="$KIT_DIR/${pair%%|*}"; rel="${pair#*|}"; dst="$TARGET/$rel"
    [[ -f "$src" ]] || { warnings+=("usage: kit file ${pair%%|*} is missing"); return 1; }
    if _path_has_symlink "$TARGET" "$dst"; then
      warnings+=("$rel: path traverses a symlink; not written, no file touched"); return 1
    fi
    mkdir -p "$(dirname "$dst")"
    if [[ "$rel" == command/dwk.md ]]; then
      _dwk_render "$src" > "$dst" || { warnings+=("could not write $rel"); return 1; }
    else
      cp "$src" "$dst" || { warnings+=("could not write $rel"); return 1; }
    fi
    copied+=("$rel (usage component)")
  done
}

# usage_remove : delete the usage component files (--update --no-usage).
usage_remove() {
  local pair rel dst
  for pair in "${USAGE_FILES[@]}"; do
    rel="${pair#*|}"; dst="$TARGET/$rel"
    if [[ -f "$dst" ]] && rm -f "$dst"; then removed_orphans+=("$rel (usage component removed)"); fi
  done
}

# --- Hash units (which unit covers which files) ------------------------------
# Every lock body_sha256 and every --update comparison uses exactly one of
# these units; the unit is chosen by the file's kind, not by the caller:
#   unit               files                                  why
#   _body_hash         agent/*.md (both modes), skill/        injected keys stripped
#                      dev-workflow/SKILL.md, skill/          (INJECTED_KEYS) so a
#                      scratch-workflow/SKILL.md,             model refresh is not drift
#                      command/*.md                           (commands carry no
#                                                             injected keys either)
#   _raw_hash          CONVENTIONS.cpp.md, CONVENTIONS.       whole file, no user-append
#                      cpp23.md, CONVENTIONS.python.md,       zone, no injected keys
#                      CONVENTIONS.go.md; CONVENTIONS.md /
#                      RULES.md only when they lack the marker
#   _rules_prefix_hash CONVENTIONS.md, RULES.md               kit prefix up to and incl.
#                                                             `## Project rules`; the
#                                                             project's suffix is never hashed
#   _raw_hash          pre-commit hook (hook/pre-commit)      whole file; sync_hook uses it
#                                                             as the baseline of a deployed hook
# A new file kind must pick its unit here first; the lock records only the
# hash of the KIT source content (see the lock schema header).

# _body_hash FILE : sha256 of the file's content with its injected keys
# (INJECTED_KEYS) stripped — the same normalization _bodies_equal applies.
# This is the "body" unit every lock baseline and --update comparison uses.
_body_hash() {
  grep -vE "$_INJECTED_LINE_RE" "$1" 2>/dev/null | shasum -a 256 | awk '{print $1}'
}

# _fm_value FILE KEY : value of the file's `KEY: value` frontmatter line,
# empty when the key is absent.
_fm_value() {
  sed -n "s/^$2:[[:space:]]*//p" "$1" 2>/dev/null | tail -n 1
}

# _raw_hash FILE : sha256 of the file's raw bytes — the comparison unit for
# the rule/convention files (no `model:`/`variant:` frontmatter to strip,
# so no _body_hash-style normalization).
_raw_hash() {
  shasum -a 256 "$1" 2>/dev/null | awk '{print $1}'
}

# _RULES_MARKER : the heading closing the kit-managed prefix of
# CONVENTIONS.md / RULES.md — everything up to and including it is
# kit-authored, everything below it is the project's own appended rules.
_RULES_MARKER='^## Project rules[[:space:]]*$'

# _rules_prefix_hash FILE : sha256 of FILE's kit-managed prefix — everything
# up to and including the first `## Project rules` heading line — raw bytes,
# no normalization (these templates carry no model:/variant: lines). Empty
# output when the file has no marker line.
_rules_prefix_hash() {
  local n
  n="$(grep -n -m1 -E "$_RULES_MARKER" "$1" 2>/dev/null | cut -d: -f1)"
  [[ -n "$n" ]] || return 0
  head -n "$n" "$1" | shasum -a 256 | awk '{print $1}'
}

# models_json AGENT FIELD : value from the kit's models.json ("" if absent).
# Project mode reads the flat top-level map (role -> {model, ...}); global
# mode (--global) reads the same fields under the "global" section (the
# session roster). Project lookups are untouched by --global.
models_json() {
  # An override wins over models.json for its field. A variant override is
  # only honored with its model: when the override names a model other than
  # the kit's, the kit's variant does not ride along (no guessed effort).
  if _override_has "$1" "$2"; then
    _override_get "$1" "$2"
    return 0
  fi
  if [[ "$2" == variant ]] && _override_has "$1" model; then
    [[ "$(_override_get "$1" model)" == "$(_kit_value "$1" model)" ]] || return 0
  fi
  _kit_value "$1" "$2"
}

# _kit_value AGENT FIELD : models.json's own value, overrides ignored (""
# when absent). Project mode reads the flat map; global mode (--global) the
# "global" section.
_kit_value() {
  local section="."
  [[ $GLOBAL_MODE -eq 1 ]] && section=".global"
  jq -r --arg a "$1" --arg f "$2" "${section}[\$a][\$f] // \"\"" "$MODELS_JSON" 2>/dev/null || true
}

# Overrides file access (see OVERRIDES_FILE). _override_has AGENT FIELD : true
# when the overrides file names FIELD for AGENT; _override_get reads it;
# _override_set writes it (atomic: temp file, then mv).
_override_has() {
  [[ $OVERRIDES_OK -eq 1 && -f "$OVERRIDES_FILE" ]] || return 1
  jq -e --arg a "$1" --arg f "$2" '.[$a] | type == "object" and has($f)' "$OVERRIDES_FILE" >/dev/null 2>&1
}
_override_get() {
  jq -r --arg a "$1" --arg f "$2" '.[$a][$f] // ""' "$OVERRIDES_FILE" 2>/dev/null || true
}
_override_set() {
  local tmp
  tmp="$(mktemp)" || return 1
  if [[ -f "$OVERRIDES_FILE" ]]; then
    jq --arg a "$1" --arg f "$2" --arg v "$3" '.[$a] = ((.[$a] // {}) + {($f): $v})' "$OVERRIDES_FILE" > "$tmp"
  else
    jq -n --arg a "$1" --arg f "$2" --arg v "$3" '{($a): {($f): $v}}' > "$tmp"
  fi && mv "$tmp" "$OVERRIDES_FILE" || { rm -f "$tmp"; return 1; }
}

# _family_unknown_warn REL MODEL ACTION : one warning per (file, model) per run.
# _reconcile_agent_family and update_agent_model both report the same fact for
# a file in one run; the second report would only repeat the first.
_FAMILY_WARNED=""
_family_unknown_warn() {
  local key="$1|$2"
  [[ -n "$2" ]] || return 0
  case "$_FAMILY_WARNED" in *"[$key]"*) return 0 ;; esac
  _FAMILY_WARNED+="[$key]"
  warnings+=("$1: model '$2' has no family_hint mapping in models.json — '# Model family' line $3 (family unknown)")
}

# _family_for_model MODEL : the family_hint of the models.json entry whose
# `model` equals MODEL — searching every top-level agent AND every "global"
# roster agent, so a model id is resolved to its family regardless of which
# roster carries it. This is how the `# Model family:` line stays truthful:
# the family is derived from the model actually being written (a user's
# replacement, a hand-set model), never inherited from the kit default.
# "" when no entry carries that model id (or the match has no family_hint):
# the family is then UNKNOWN — the caller must NOT inherit any default; the
# family line is removed and a warning says the family is unknown.
_family_for_model() {
  jq -r --arg m "$1" '
    ([to_entries[] | select(.key != "global" and .key != "prices" and .key != "renamed" and .key != "retired") | .value] + [.global[]?])
    | map(select(.model == $m))[0].family_hint // ""' \
    "$MODELS_JSON" 2>/dev/null || true
}

# _remove_fm_line FILE KEY : delete the `KEY:`-prefixed line, if present.
# The removal half of the family-line contract: a model whose family cannot
# be derived must not keep a stale family header from a previous model.
_remove_fm_line() {
  local file="$1" key="$2" tmp
  grep -q "^${key}:" "$file" 2>/dev/null || return 0
  tmp="$(mktemp)" || return 1
  grep -v "^${key}:" "$file" > "$tmp" || { rm -f "$tmp"; return 1; }
  mv "$tmp" "$file"
}

# _reconcile_agent_family DST REL MODEL : bring the `# Model family:` line in
# line with MODEL — the model actually in the file, or the one being written.
# Resolves MODEL through _family_for_model: a mapping upserts the line (a
# no-op write is skipped when it already says exactly that); no mapping
# (missing models.json included) REMOVES the line and warns — an unknown
# family never inherits a default, and a stale header never survives a model
# swap. update_agent_model calls this on EVERY path, so the header stays
# correct even when the model/variant logic early-returns (kept model,
# missing models.json, no kit default, unchanged model/variant); a wrong
# lineage header would defeat the cross-lineage review check, so the warning
# repeating on later runs is accepted.
_reconcile_agent_family() {
  local dst="$1" rel="$2" model="$3" family current
  family="$(_family_for_model "$model")"
  current="$(_fm_value "$dst" "# Model family")"
  if [[ -z "$family" ]]; then
    # No model line at all (a fresh body copy, before the model refresh
    # re-injects it) is not an unknown family: drop the stale header silently.
    _family_unknown_warn "$rel" "$model" "removed"
    if [[ -n "$current" ]]; then
      _remove_fm_line "$dst" "# Model family" || warnings+=("could not remove the family line of $rel")
    fi
  elif [[ "$current" != "$family." ]]; then
    _upsert_fm_key "$dst" "# Model family" "$family." "model" || warnings+=("could not update the family line of $rel")
  fi
}

# _jsonc_strip_comments FILE : best-effort JSONC -> JSON on stdout. A
# character-level, string-aware scan that strips `//` line comments, `/* */`
# block comments (multi-line included) and trailing commas before a closing
# `}` or `]` (across newlines too) — the constructs a hand-edited jsonc
# accumulates. A `//` or `/*` inside a JSON string like "https://..." is
# preserved. Still best effort: the shadowing check below only needs a
# parse good enough for real-world jsonc, and jq failures there are caught
# and reported.
_jsonc_strip_comments() {
  awk '
  function flush() { if (pending) { out = out "," pws; pending = 0; pws = "" } }
  BEGIN { in_str = 0; in_block = 0; pending = 0; pws = ""; out = "" }
  {
    if (NR > 1) { if (pending) pws = pws "\n"; else out = out "\n" }
    line = $0
    i = 1
    n = length(line)
    while (i <= n) {
      c = substr(line, i, 1)
      if (in_block) {
        if (substr(line, i, 2) == "*/") { in_block = 0; i += 2 } else i++
        continue
      }
      if (in_str) {
        out = out c
        if (c == "\\") { out = out substr(line, i + 1, 1); i += 2; continue }
        if (c == "\"") in_str = 0
        i++
        continue
      }
      two = substr(line, i, 2)
      if (two == "//") break
      if (two == "/*") { in_block = 1; i += 2; continue }
      if (c == "\"") { flush(); in_str = 1; out = out c; i++; continue }
      if (c == ",") { if (!pending) { pending = 1; pws = "" }; i++; continue }
      if (c == " " || c == "\t" || c == "\r") { if (pending) pws = pws c; else out = out c; i++; continue }
      if (c == "}" || c == "]") { pending = 0; pws = ""; out = out c; i++; continue }
      flush()
      out = out c
      i++
    }
  }
  END { flush(); printf "%s", out }' "$1"
}

# warn_shadowed_agents : global-mode-only check — an inline `agent` entry in
# the config directory's opencode.json(c) shadows the kit-managed agent file
# of the same name (inline config wins over agent files), so the roster
# would silently keep running from the jsonc instead of the kit. Detection
# only: the jsonc is the user's file and is never modified by the kit —
# removing the inline entries is the user's manual migration step.
warn_shadowed_agents() {
  local cfg json src name inline_names
  local names=()
  for src in "$AGENT_SRC_DIR"/*.md; do
    [[ -f "$src" ]] || continue
    names+=("$(basename "$src" .md)")
  done
  [[ ${#names[@]} -gt 0 ]] || return 0
  for cfg in "$TARGET/opencode.jsonc" "$TARGET/opencode.json"; do
    [[ -f "$cfg" ]] || continue
    json="$(_jsonc_strip_comments "$cfg")"
    if ! inline_names="$(jq -r '(.agent // {} | keys[]?)' <<<"$json" 2>/dev/null)"; then
      warnings+=("could not parse $cfg — the inline-agent shadowing check was skipped for it, compare it by hand")
      continue
    fi
    while IFS= read -r name; do
      [[ -n "$name" ]] || continue
      [[ " ${names[*]} " == *" $name "* ]] || continue
      warnings+=("$cfg defines an inline 'agent.$name' entry that SHADOWS the kit-managed agent/$name.md just installed — inline config wins over agent files, so '$name' keeps running from the jsonc, not from the kit. Remove that entry from $cfg to finish the migration (the kit never edits the file itself)")
    done <<<"$inline_names"
  done
}

# --- Lock file ---------------------------------------------------------------
# .opencode/.dev-workflow-kit-lock.json records, for each kit-managed file,
# what the kit last synced into the target. Written by BOTH plain install and
# --update; read by --update. Shape (jq dynamic-key upserts — one level of
# nesting per file, no flat-key gymnastics needed):
#   { "version": 1,
#     "kit_version": "0.1.0",        <- the KIT RELEASE last synced (stamped
#                                       by every lock write, from the kit's
#                                       VERSION file; absent = pre-versioning
#                                       lock / unknown VERSION) — NOT to be
#                                       confused with "version", the LOCK
#                                       FORMAT version (schema of this file)
#     "files": {
#       "agent/cheap-code.md": { "body_sha256": "<kit source body hash at sync
#                           time, model:/variant: lines stripped>",
#                          "model": "<model last injected>", "variant": "..." },
#       "skill/dev-workflow/SKILL.md": { "body_sha256": "..." },
#       "CONVENTIONS.md": { "body_sha256": "<kit prefix hash: everything up
#                           to and including the `## Project rules` line>
#                           (whole-file hash when the marker is absent)" },
#       "RULES.md": { "body_sha256": "<same prefix-hash rule>" },
#       "CONVENTIONS.cpp.md": { "body_sha256": "<whole-file sha256>" } } }
# body_sha256 = hash of the KIT'S SOURCE content that was last synced (not
# of the target): _body_hash (model:/variant: lines stripped) for agents and
# the skill, raw prefix/file bytes for the six rule/convention files.
# The pre-commit hook is the one non-agent entry: "hook/pre-commit" with
# body_sha256 = raw hash of the kit hook. Recorded by install and --update
# whenever the deployed hook is identical to the kit hook
# (lock_record_hook_if_synced); sync_hook reads it to tell a previous kit
# version's hook from a user's own hook.
# Forward-compat: the lock version stays 1 although "hook/pre-commit" is a new
# key shape. An OLDER kit's --update prunes that key (out-of-pattern) and its
# --doctor reports drift; the next new-kit --update re-derives the baseline
# (_hook_is_past_kit).
# model/variant = what the kit last injected for that agent (recorded ""
# when none; "" is also what a missing entry reads as, which is exactly
# the conservative bootstrap signal for --update: a missing lock, a missing
# entry or a recorded-empty model all mean "cannot prove the user untouched
# it — never overwrite, record the current state as the new baseline"). A
# file preserved as a local customization gets NO body/model update in its
# entry: it was never synced to the current kit content, so there is nothing
# new to baseline.
LOCK_OK=0
LOCK_WARNED=""
LOCK_WRITTEN=0

# lock_init : make sure the lock file exists and is valid before any lock
# write. Soft-fails (warning + return 1): both modes degrade to conservative
# behavior without a usable lock, they never fail because of it (--update's
# hard jq/shasum precondition is checked separately, before lock_init runs).
lock_init() {
  local tmp
  if [[ -f "$LOCK_FILE" ]]; then
    if jq -e 'type == "object" and (.files | type == "object")' "$LOCK_FILE" >/dev/null 2>&1; then
      LOCK_OK=1
      return 0
    fi
    warnings+=("lock file ${LOCK_FILE#$TARGET/} is not valid JSON — left untouched, no sync baselines recorded (--update will run in conservative bootstrap mode)")
    return 1
  fi
  tmp="$(mktemp)" || { warnings+=("could not create a temp file for the lock file"); return 1; }
  # Created WITH the current kit_version stamped ("" when the VERSION file is
  # missing — the field is then simply absent, same as a pre-versioning lock).
  if jq -n --arg kv "$KIT_VERSION" '{ version: 1, files: {} } + (if $kv != "" then { kit_version: $kv } else {} end)' > "$tmp" \
      && mkdir -p "$(dirname "$LOCK_FILE")" && mv "$tmp" "$LOCK_FILE"; then
    LOCK_OK=1
    LOCK_WRITTEN=1
    return 0
  fi
  rm -f "$tmp"
  warnings+=("could not write the lock file ${LOCK_FILE#$TARGET/} — no sync baselines recorded (--update will run in conservative bootstrap mode)")
  return 1
}

# lock_get REL FIELD : value from the lock file, "" when absent (a missing
# lock/entry is the bootstrap signal, never an error).
lock_get() {
  [[ -f "$LOCK_FILE" ]] || return 0
  jq -r --arg f "$1" --arg k "$2" '.files[$f][$k] // ""' "$LOCK_FILE" 2>/dev/null || true
}

# lock_has_model REL : true when REL's entry actually carries a "model" key —
# distinguishes "kit recorded that it injected no model" (key present, empty)
# from "no record at all" (key absent = --update bootstrap signal).
lock_has_model() {
  [[ -f "$LOCK_FILE" ]] || return 1
  jq -e --arg f "$1" '.files[$f] | type == "object" and has("model")' "$LOCK_FILE" >/dev/null 2>&1
}

# lock_set REL FIELD VALUE : upsert one field of REL's entry. No-op unless
# lock_init succeeded (LOCK_OK=1); a jq failure warns once and keeps going —
# lock problems must never fail the install or the update.
lock_set() {
  [[ $LOCK_OK -eq 1 ]] || return 0
  local tmp
  tmp="$(mktemp)" || { [[ -n "$LOCK_WARNED" ]] || { warnings+=("could not create a temp file for the lock file"); LOCK_WARNED=1; }; return 1; }
  # Every lock write also stamps kit_version (when known), so the field
  # converges to the version of the last successful sync.
  if jq --arg f "$1" --arg k "$2" --arg v "$3" --arg kv "$KIT_VERSION" \
      '.files[$f][$k] = $v | (if $kv != "" then .kit_version = $kv else . end)' "$LOCK_FILE" > "$tmp" 2>/dev/null \
      && mv "$tmp" "$LOCK_FILE"; then
    LOCK_WRITTEN=1
    return 0
  fi
  rm -f "$tmp"
  [[ -n "$LOCK_WARNED" ]] || { warnings+=("could not update the lock file ${LOCK_FILE#$TARGET/} — sync baselines may be missing (--update will run conservatively)"); LOCK_WARNED=1; }
  return 1
}

# lock_del REL : drop REL's entry from the lock (orphan pruning). No-op unless
# lock_init succeeded; a jq failure warns, like lock_set.
lock_del() {
  [[ $LOCK_OK -eq 1 ]] || return 0
  local tmp
  tmp="$(mktemp)" || return 1
  if jq --arg f "$1" 'del(.files[$f])' "$LOCK_FILE" > "$tmp" 2>/dev/null && mv "$tmp" "$LOCK_FILE"; then
    LOCK_WRITTEN=1
    return 0
  fi
  rm -f "$tmp"
  warnings+=("could not drop $1 from the lock file ${LOCK_FILE#$TARGET/}")
  return 1
}

# lock_set_components COMP... : record the run's component selection in the
# lock's additive "components" array (schema version unchanged: a lock
# without the field is still a valid lock — --update then treats every
# already-installed file as eligible, the pre-components behavior).
# No-op unless lock_init succeeded; a jq failure warns once, like lock_set.
lock_set_components() {
  [[ $LOCK_OK -eq 1 ]] || return 0
  local tmp json="[" first=1 c
  for c in "$@"; do
    [[ $first -eq 1 ]] || json+=","
    json+="\"$c\""
    first=0
  done
  json+="]"
  tmp="$(mktemp)" || { [[ -n "$LOCK_WARNED" ]] || { warnings+=("could not create a temp file for the lock file"); LOCK_WARNED=1; }; return 1; }
  if jq --argjson comps "$json" '.components = $comps' "$LOCK_FILE" > "$tmp" 2>/dev/null \
      && mv "$tmp" "$LOCK_FILE"; then
    LOCK_WRITTEN=1
    return 0
  fi
  rm -f "$tmp"
  [[ -n "$LOCK_WARNED" ]] || { warnings+=("could not record the installed components in the lock file ${LOCK_FILE#$TARGET/}"); LOCK_WARNED=1; }
  return 1
}

# lock_union_components COMP... : union the given components into the
# lock's existing "components" array. Used by BOTH --update --only (add a
# component later) and plain install with --only (re-running a selective
# install must not SHRINK the recorded selection — a later plain --update
# would silently stop syncing the components already installed). With no
# existing array, a fresh one is written; nothing is written when the union
# would be empty (an empty array must never masquerade as a selection).
lock_union_components() {
  [[ $LOCK_OK -eq 1 ]] || return 0
  local existing=() c
  while IFS= read -r c; do
    [[ -n "$c" ]] && existing+=("$c")
  done < <(jq -r 'if (.components | type) == "array" then (.components | .[]) else empty end' "$LOCK_FILE" 2>/dev/null || true)
  for c in "$@"; do
    [[ " ${existing[*]} " == *" $c "* ]] || existing+=("$c")
  done
  [[ ${#existing[@]} -gt 0 ]] || return 0
  lock_set_components "${existing[@]}"
}

# lock_record_if_synced SRC DST REL HAS_MODEL : install-mode baseline
# recording — when the target's body matches the kit's (freshly copied or
# still identical), record the kit's body hash and the target's current
# model/variant as the lock baseline (model/variant fields only for agents,
# HAS_MODEL=1). Diverged targets get no entry: nothing was synced.
#
# The model/variant record is deliberately guarded: it happens ONLY when the
# kit injected them this run (agent freshly copied, i.e. in fresh_agents —
# the injected default IS the new baseline) or when the lock carries no
# model entry for the agent yet (bootstrap of a pre-lock install — the same
# conservative philosophy as --update's bootstrap: baseline the current
# state). A body-matching agent that already has a lock entry keeps its
# recorded model/variant untouched: the target's current value may be a
# hand-set customization, and recording it would disguise it as the
# kit-injected default — a later --update would then wrongly treat it as
# refreshable and clobber it back to models.json's default.
lock_record_if_synced() {
  local src="$1" dst="$2" rel="$3" has_model="$4" m v name
  [[ -f "$dst" ]] && _bodies_equal "$src" "$dst" || return 0
  lock_set "$rel" body_sha256 "$(_body_hash "$src")"
  [[ $has_model -eq 1 ]] || return 0
  name="${rel#agent/}"; name="${name%.md}"
  if [[ " ${fresh_agents[*]} " != *" $name "* ]] && lock_has_model "$rel"; then
    return 0
  fi
  m="$(_fm_value "$dst" model)"
  v="$(_fm_value "$dst" variant)"
  lock_set "$rel" model "$m"
  lock_set "$rel" variant "$v"
}

# lock_record_rules_if_synced REL : install-mode baseline for one of the
# six rule/convention files (CONVENTIONS.md, RULES.md — CONVENTIONS.
# cpp.md, CONVENTIONS.cpp23.md, CONVENTIONS.python.md and CONVENTIONS.go.md
# are never copied by install so they never get one here).
# Records the kit's comparison-unit hash — the `## Project rules` prefix
# hash for marker-bearing files, the whole-file raw hash otherwise — when
# the target's own unit matches the kit's (freshly copied above, or still
# identical). A diverged target gets no entry: nothing was synced.
lock_record_rules_if_synced() {
  local rel="$1" src="$KIT_DIR/workflow/templates/$1" dst="$TARGET/$1" kit_hash
  [[ -f "$src" && -f "$dst" ]] || return 0
  if grep -q -E "$_RULES_MARKER" "$src" && grep -q -E "$_RULES_MARKER" "$dst"; then
    kit_hash="$(_rules_prefix_hash "$src")"
    [[ "$(_rules_prefix_hash "$dst")" == "$kit_hash" ]] || return 0
  else
    kit_hash="$(_raw_hash "$src")"
    [[ "$(_raw_hash "$dst")" == "$kit_hash" ]] || return 0
  fi
  lock_set "$rel" body_sha256 "$kit_hash"
}

# _hook_is_past_kit HASH : true (exit 0) when HASH — the raw sha256 of some
# deployed hook — equals the pre-commit hook at a PAST kit commit (every commit
# in the kit's git history that touched workflow/hooks/pre-commit.sh). This
# identifies a hook a previous kit version deployed, for a lock with no hook
# baseline. A tarball kit has no git history: this then returns false.
_hook_is_past_kit() {
  local sha rev prefix
  # `git log` paths are relative to KIT_DIR, but `rev:path` needs the path from
  # the repository root: --show-prefix bridges a kit checked out as a subdirectory.
  prefix="$(git -C "$KIT_DIR" rev-parse --show-prefix 2>/dev/null)" || return 1
  while IFS= read -r sha; do
    rev="$sha:${prefix}workflow/hooks/pre-commit.sh"
    git -C "$KIT_DIR" cat-file -e "$rev" 2>/dev/null || continue
    [[ "$(git -C "$KIT_DIR" show "$rev" | shasum -a 256 | awk '{print $1}')" == "$1" ]] && return 0
  done < <(git -C "$KIT_DIR" log --format=%H -- workflow/hooks/pre-commit.sh 2>/dev/null)
  return 1
}

# lock_record_hook_if_synced : record the hook/pre-commit baseline when the
# deployed hook is identical to the kit hook (the same "matches the kit, then
# baseline" rule as the other lock_record_* helpers). A user's own hook, or a
# parked one, gets no baseline. No-op without a lock (lock_set is then a no-op),
# so it is called both at the end of sync_hook (--update, where the lock already
# exists) and from the install lock block, which runs after lock_init.
lock_record_hook_if_synced() {
  local hooks
  hooks="$(git -C "$TARGET" rev-parse --git-path hooks 2>/dev/null)" || return 0
  [[ "$hooks" = /* ]] || hooks="$TARGET/$hooks"
  cmp -s "$KIT_DIR/workflow/hooks/pre-commit.sh" "$hooks/pre-commit" 2>/dev/null || return 0
  lock_set hook/pre-commit body_sha256 "$(_raw_hash "$KIT_DIR/workflow/hooks/pre-commit.sh")"
}

# sync_hook : pre-commit hook install/sync — shared by install and --update.
# The hook's baseline is the lock key hook/pre-commit (body_sha256 = raw hash
# of the kit hook at last sync). The deployed hook is classified:
#   - absent                         -> copied, baseline recorded;
#   - identical to the kit hook      -> up to date, baseline refreshed;
#   - equal to the baseline          -> a previous kit version's hook, untouched
#                                       since the last sync: overwritten, baseline
#                                       refreshed (reported as an update);
#   - no baseline, bytes equal to a  -> a legacy kit hook (pre-baseline install):
#     hook at a past kit commit         overwritten the same way;
#   - anything else                  -> a user's own hook: kept, the kit's hook
#                                       parked as pre-commit.dev-workflow-kit.
# The alt file itself is deliberately NOT lock-tracked. Fills the shared
# report arrays.
sync_hook() {
  local dep_hash base_hash
  HOOKS_DIR="$(git -C "$TARGET" rev-parse --git-path hooks)"
  [[ "$HOOKS_DIR" = /* ]] || HOOKS_DIR="$TARGET/$HOOKS_DIR"
  HOOK_DST="$HOOKS_DIR/pre-commit"
  HOOK_SRC="$KIT_DIR/workflow/hooks/pre-commit.sh"
  # core.hooksPath can put the hooks dir in repo content (or a symlink): refuse
  # before any write. The walk starts at the hooks dir's parent, so an absolute
  # hooks path outside the repo is not refused for being outside TARGET.
  if _path_has_symlink "$(dirname "$HOOKS_DIR")" "$HOOK_DST"; then
    warnings+=("pre-commit hook: path traverses a symlink; not written, no file touched")
    return
  fi

  if [[ ! -e "$HOOK_DST" ]]; then
    mkdir -p "$HOOKS_DIR"
    cp "$HOOK_SRC" "$HOOK_DST" && chmod +x "$HOOK_DST"
    copied+=("$(git -C "$TARGET" rev-parse --git-dir)/hooks/pre-commit")
  elif cmp -s "$HOOK_SRC" "$HOOK_DST"; then
    if [[ $UPDATE -eq 1 ]]; then
      up_to_date+=("$(git -C "$TARGET" rev-parse --git-dir)/hooks/pre-commit")
    else
      skipped+=("$(git -C "$TARGET" rev-parse --git-dir)/hooks/pre-commit (identical)")
    fi
  else
    dep_hash="$(_raw_hash "$HOOK_DST")"
    base_hash="$(lock_get hook/pre-commit body_sha256)"
    if [[ -n "$base_hash" && "$dep_hash" == "$base_hash" ]] || { [[ -z "$base_hash" ]] && _hook_is_past_kit "$dep_hash"; }; then
      # A kit-owned hook of a previous version: upgrade it in place.
      if cp "$HOOK_SRC" "$HOOK_DST" && chmod +x "$HOOK_DST"; then
        updated_body+=("$(git -C "$TARGET" rev-parse --git-dir)/hooks/pre-commit (kit hook upgraded from a previous kit version)")
      else
        warnings+=("could not upgrade the pre-commit hook from a previous kit version")
      fi
    else
      HOOK_ALT="$HOOKS_DIR/pre-commit.dev-workflow-kit"
      if [[ -e "$HOOK_ALT" ]]; then
        warnings+=("a different pre-commit hook exists AND ${HOOK_ALT#$TARGET/} also exists — manual merge required, nothing copied; the kit's hook is NOT active until the merge is done")
      else
        cp "$HOOK_SRC" "$HOOK_ALT" && chmod +x "$HOOK_ALT"
        warnings+=("existing pre-commit hook kept; kit's hook installed as ${HOOK_ALT#$TARGET/} — Git does NOT execute this file (only .git/hooks/pre-commit is executed): the kit's hook stays INACTIVE until you merge the two by hand")
      fi
    fi
  fi
  lock_record_hook_if_synced
}

# --- --update mode -----------------------------------------------------------
# Lock-driven sync of the kit-managed files into an already-initialized
# project. Never touches project-state files, never prompts (no TTY reads),
# CI-safe. See the header comment for the full contract.

# update_agent_model DST REL AGENT : --update model/variant handling for an
# EXISTING agent file (fresh copies inject the effective default directly).
# The effective value is the overrides file's when it names one, else
# models.json's (see models_json). Per agent, independent of the body outcome:
#   - no recorded model in the lock (bootstrap: pre---update-era install):
#     cannot tell a user choice from a kit injection — record the file's
#     CURRENT model/variant as the baseline, touch nothing;
#   - a hand-set value (differs from the lock's last kit-injected value AND
#     from models.json's own default, and the overrides file has no value for
#     that field yet) is MIGRATED: written to the overrides file and reported —
#     the user's choice becomes an explicit override, and no longer counts as
#     frozen customization. A value equal to the kit default only heals the
#     stale lock record;
#   - the file is reconciled to the effective value whenever they differ
#     (override > models.json default), reported with its reason; an emptied
#     kit variant removes the variant line. The lock records what the file now
#     holds, so the next run sees a kit-injected value again.
# An unreadable overrides file (OVERRIDES_OK=0) stops the model reconciliation
# for the agent: a hand-set value must never be overwritten because the file
# that would protect it cannot be read. The `# Model family:` line has no user
# state: _reconcile_agent_family runs on EVERY path below, derived from the
# model actually in the file (the reconcile arm then re-derives it).
update_agent_model() {
  local dst="$1" rel="$2" agent="$3"
  local target_model target_variant lock_model lock_variant
  local desired_model desired_variant desired_family field cur lk reason
  target_model="$(_fm_value "$dst" model)"
  target_variant="$(_fm_value "$dst" variant)"
  _reconcile_agent_family "$dst" "$rel" "$target_model"
  if ! lock_has_model "$rel"; then
    # Bootstrap: no recorded model (pre---update-era install) — cannot tell a
    # user choice from a kit injection, so treat the current value as
    # user-set and just baseline it for future runs.
    lock_set "$rel" model "$target_model"
    lock_set "$rel" variant "$target_variant"
    return
  fi
  lock_model="$(lock_get "$rel" model)"
  lock_variant="$(lock_get "$rel" variant)"
  if [[ $OVERRIDES_OK -eq 0 ]]; then
    warnings+=("$rel: model/variant not reconciled — the overrides file is unreadable (see the warning above)")
    return
  fi
  # Migration: a hand-set value with no override yet becomes one. A value
  # equal to models.json's own default is not a choice that conflicts with
  # the kit — it only means the lock's record is stale — so it is not pinned.
  for field in model variant; do
    if [[ $field == model ]]; then cur="$target_model"; lk="$lock_model"; else cur="$target_variant"; lk="$lock_variant"; fi
    if [[ -n "$cur" && "$cur" != "$lk" && "$cur" != "$(_kit_value "$agent" "$field")" ]] && ! _override_has "$agent" "$field"; then
      if _override_set "$agent" "$field" "$cur"; then
        migrated+=("$rel: hand-set $field '$cur' moved to $(basename "$OVERRIDES_FILE") — it now wins over models.json")
      else
        warnings+=("could not write the $field override for $rel — hand-set value left in place")
        return
      fi
    fi
  done
  [[ $MODELS_OK -eq 1 ]] || return
  desired_model="$(models_json "$agent" model)"
  desired_variant="$(models_json "$agent" variant)"
  [[ -n "$desired_model" ]] || return
  if [[ "$target_model" == "$desired_model" && "$target_variant" == "$desired_variant" ]]; then
    # Already the effective value: only the baseline may need moving.
    if [[ "$desired_model" != "$lock_model" || "$desired_variant" != "$lock_variant" ]]; then
      lock_set "$rel" model "$desired_model"
      lock_set "$rel" variant "$desired_variant"
    fi
    return
  fi
  reason="models.json default"
  _override_has "$agent" model && reason="override"
  _override_has "$agent" variant && reason="override"
  desired_family="$(_family_for_model "$desired_model")"
  [[ -n "$desired_family" ]] || _family_unknown_warn "$rel" "$desired_model" "removed"
  if set_agent_model "$dst" "$desired_model" "$desired_variant" "$desired_family"; then
    [[ -n "$desired_variant" ]] || _remove_fm_line "$dst" variant
    lock_set "$rel" model "$desired_model"
    lock_set "$rel" variant "$desired_variant"
    updated_model+=("$rel (${target_model:-<none>}${target_variant:+/$target_variant} → $desired_model${desired_variant:+/$desired_variant}; $reason)")
  else
    warnings+=("could not update the model of $rel")
  fi
}

# _park_sibling SRC SIBLING REL REASON : park the kit's current version next
# to a file that must not be auto-overwritten (local customization or
# conservative bootstrap) — write/refresh the sibling only when its content
# actually changed, and report under "Needs manual merge".
_park_sibling() {
  local src="$1" sibling="$2" rel="$3" reason="$4"
  if [[ ! -f "$sibling" ]]; then
    cp "$src" "$sibling" || warnings+=("could not write ${sibling#$TARGET/}")
    manual_merge+=("$rel $reason — new kit version available at ${sibling#$TARGET/} for manual merge; not applied automatically")
  elif ! cmp -s "$src" "$sibling"; then
    cp "$src" "$sibling"
    manual_merge+=("$rel $reason — new kit version saved to ${sibling#$TARGET/} (previous sibling was stale); not applied automatically")
  else
    manual_merge+=("$rel $reason — new kit version already at ${sibling#$TARGET/} for manual merge; not applied automatically")
  fi
}

# _diff_summary A B : compact size of the difference between two files, with
# the injected keys stripped as in _bodies_equal — "+N/-M lines". Used for the
# bootstrap verdict so a parked file says how far it is from the kit.
_diff_summary() {
  diff <(grep -vE "$_INJECTED_LINE_RE" "$1") <(grep -vE "$_INJECTED_LINE_RE" "$2") \
    | awk '/^>/{a++} /^</{d++} END{printf "+%d/-%d lines", a+0, d+0}'
}

# _bootstrap_reason SUMMARY : the verdict for a diverged file with NO lock
# baseline. Origin is unknown, so it is never called "customized": it is
# parked with the diff size against the kit, for a manual decision.
_bootstrap_reason() {
  echo "diverged, origin unknown — no lock baseline: $1 vs the kit body (install from before --update?)"
}

# update_body_3way SRC DST REL HASH_CMD : the lock-driven three-way body
# decision shared by --update for an EXISTING target file — untouched since
# the last sync → adopt the kit's current content; customized → frozen
# (sibling parked); no baseline → conservative bootstrap. HASH_CMD names the
# hash function defining the comparison unit (_body_hash for agent files,
# _raw_hash for the rule/convention files). It reports through two globals
# the callers use for their own reporting:
#   BODY_UPDATED=1  the body was replaced with the kit's current content
#   BODY_CURRENT=1  the body was already current, nothing was written
update_body_3way() {
  local src="$1" dst="$2" rel="$3" hash_cmd="$4"
  local kit_hash target_hash lock_hash sibling
  BODY_UPDATED=0
  BODY_CURRENT=0
  if _path_has_symlink "$TARGET" "$dst"; then
    warnings+=("$rel: path traverses a symlink; not written, no file touched")
    return
  fi
  kit_hash="$("$hash_cmd" "$src")"
  target_hash="$("$hash_cmd" "$dst")"
  lock_hash="$(lock_get "$rel" body_sha256)"
  sibling="$dst.dev-workflow-kit-new"

  if [[ "$target_hash" == "$kit_hash" ]]; then
    # The body already equals the kit's current content (whatever the lock
    # says): nothing to write. A parked sibling from an earlier divergence is
    # stale now and goes (§3.4 item 4); the lock baseline is brought current.
    BODY_CURRENT=1
    [[ "$lock_hash" == "$kit_hash" ]] || lock_set "$rel" body_sha256 "$kit_hash"
    _prune_stale_sibling "$sibling" "$rel"
  elif [[ -n "$lock_hash" && "$target_hash" == "$lock_hash" ]]; then
    # Body untouched since the last sync, kit changed: safe to adopt the
    # kit's current content. The caller restores the file's own
    # model:/variant: frontmatter after the copy (the kit source carries
    # none); the model refresh may then upsert the new default over it.
    if ! cp "$src" "$dst"; then
      warnings+=("could not update $rel")
      return
    fi
    BODY_UPDATED=1
    lock_set "$rel" body_sha256 "$kit_hash"
    _prune_stale_sibling "$sibling" "$rel"
  elif [[ $GLOBAL_MODE -eq 1 ]]; then
    # Global mode: body customization is unsupported (§3.4 item 2). A
    # diverged body is overwritten with the kit's current content; the
    # previous file is kept once as <file>.dev-workflow-kit-prev, with a
    # warning. Covers both a lock-proven customization and a bootstrap
    # divergence (origin unknown).
    _overwrite_with_prev "$src" "$dst" "$rel" "$kit_hash"
  elif [[ -n "$lock_hash" ]]; then
    # Body differs from the lock baseline: locally customized since the
    # last sync — never overwritten, no baseline update (still diverged,
    # nothing new to record).
    _park_sibling "$src" "$sibling" "$rel" "was locally customized"
  else
    # Bootstrap: no recorded baseline (pre---update-era install).
    # Conservative: a diverged body is left alone with a
    # .dev-workflow-kit-new sibling — never silently clobbered.
    _park_sibling "$src" "$sibling" "$rel" "$(_bootstrap_reason "$(_diff_summary "$src" "$dst")")"
  fi
}

# _prune_stale_sibling SIBLING REL : the target body equals the kit body
# again, so a parked .dev-workflow-kit-new sibling no longer holds anything
# new — remove it and report it (§3.4 item 4).
_prune_stale_sibling() {
  local sib="$1" rel="$2"
  [[ -e "$sib" ]] || return 0
  if rm -f "$sib"; then
    pruned_siblings+=("$rel — body matches the kit again; parked ${sib##*/} removed")
  else
    warnings+=("could not remove the stale ${sib#$TARGET/} (its body now matches the kit)")
  fi
}

# _overwrite_with_prev SRC DST REL KIT_HASH : global-mode replacement of a
# diverged body (§3.4 item 2). The previous file is kept as DST.dev-workflow-
# kit-prev (one copy: a previous -prev is replaced), the kit's content is
# adopted, the baseline is recorded. If the backup cannot be written the file
# is left untouched and the kit version is parked for a manual merge instead.
_overwrite_with_prev() {
  local src="$1" dst="$2" rel="$3" kit_hash="$4" prev="$2.dev-workflow-kit-prev"
  if ! cp "$dst" "$prev" 2>/dev/null; then
    warnings+=("$rel: could not keep the previous copy as ${prev#$TARGET/} — left in place; kit version parked for a manual merge")
    _park_sibling "$src" "$dst.dev-workflow-kit-new" "$rel" "was locally customized (backup failed)"
    return
  fi
  if ! cp "$src" "$dst"; then
    warnings+=("could not update $rel")
    return
  fi
  BODY_UPDATED=1
  lock_set "$rel" body_sha256 "$kit_hash"
  _prune_stale_sibling "$dst.dev-workflow-kit-new" "$rel"
  warnings+=("$rel: body differs from the kit — overwritten by the kit (global mode does not support body edits); the previous file is kept as ${prev#$TARGET/}")
}

# update_sync_managed SRC DST REL HAS_MODEL AGENT : one kit-managed file
# under --update. Body first (update_body_3way), then — for agents — the
# model/variant refresh. Never overwrites a customized body, never prompts.
update_sync_managed() {
  local src="$1" dst="$2" rel="$3" has_model="$4" agent="$5"
  if _path_has_symlink "$TARGET" "$dst"; then
    warnings+=("$rel: path traverses a symlink; not written, no file touched")
    return
  fi
  # A file the §3.6 migration marked customized is the winner (OD-7): it is
  # out of the auto-sync set in every mode, never overwritten — even by a
  # plain --update without --migrate.
  if [[ "$(lock_get "$rel" customized)" == true || "$(lock_get "$rel" auto_sync)" == false ]]; then
    return 0
  fi

  if [[ ! -f "$dst" ]]; then
    # New kit file since the project's last install: plain copy + baseline
    # (+ default model injection, no availability menu — --update never
    # prompts).
    mkdir -p "$(dirname "$dst")"
    if ! cp "$src" "$dst"; then
      warnings+=("could not copy $rel")
      return
    fi
    copied+=("$rel (new in kit)")
    lock_set "$rel" body_sha256 "$(_body_hash "$src")"
    if [[ $has_model -eq 1 && $MODELS_OK -eq 1 ]]; then
      local km kv kf
      km="$(models_json "$agent" model)"
      kv="$(models_json "$agent" variant)"
      kf="$(_family_for_model "$km")"
      if [[ -n "$km" ]]; then
        [[ -n "$kf" ]] || warnings+=("$rel: model '$km' has no family_hint mapping in models.json — '# Model family' line omitted (family unknown)")
        if set_agent_model "$dst" "$km" "$kv" "$kf"; then
          lock_set "$rel" model "$km"
          lock_set "$rel" variant "$kv"
        else
          warnings+=("could not write model into $rel")
        fi
      else
        warnings+=("no model configured in models.json for agent '$agent'")
      fi
    fi
    return
  fi

  # The kit copy wipes the injected frontmatter, so snapshot it first to
  # restore it right after the body update (the model refresh below may
  # then upsert the new default over it).
  local prev_model="" prev_variant=""
  if [[ $has_model -eq 1 ]]; then
    prev_model="$(_fm_value "$dst" model)"
    prev_variant="$(_fm_value "$dst" variant)"
  fi

  update_body_3way "$src" "$dst" "$rel" _body_hash

  if [[ $BODY_UPDATED -eq 1 ]]; then
    updated_body+=("$rel")
    if [[ $has_model -eq 1 && -n "$prev_model" ]]; then
      # The kit copy wiped the injected frontmatter: restore the model/
      # variant the file had. The family line is deliberately NOT restored
      # here — update_agent_model below reconciles it on every path from
      # the model actually in the file (single place for the family logic).
      if ! set_agent_model "$dst" "$prev_model" "$prev_variant"; then
        warnings+=("could not restore the model line of $rel after the body update")
      fi
    fi
  fi

  # Model/variant default refresh — independent of the body outcome above.
  local n_model_before=${#updated_model[@]}
  if [[ $has_model -eq 1 ]]; then
    update_agent_model "$dst" "$rel" "$agent"
  fi
  # A body-current file lands under "Up to date" only when no model/variant
  # refresh happened for it — a refreshed file is reported under
  # "Updated (model)" and must not also appear here.
  if [[ $BODY_CURRENT -eq 1 && ${#updated_model[@]} -eq $n_model_before ]]; then
    up_to_date+=("$rel")
  fi
}

# --- Rule/convention files under --update ------------------------------------
# Same "ours vs theirs" contract as the agents (see the --update header
# contract above). Two differences: they are never CREATED by --update, and
# CONVENTIONS.md / RULES.md split at their `## Project rules` heading.

# update_convention_split SRC DST REL : `## Project rules`-split sync for
# CONVENTIONS.md / RULES.md. Both files must carry the marker (the caller
# checks): the kit-managed prefix (up to and including the marker line) is
# compared and replaced as a unit, the target's suffix below it is preserved
# byte-for-byte. No model:/variant: frontmatter here — the prefix's raw
# bytes are hashed directly. The lock records the prefix hash only; a
# customized kit part or a missing baseline records nothing (a file is never
# baselined as "matching" content it doesn't).
update_convention_split() {
  local src="$1" dst="$2" rel="$3"
  local kit_hash target_hash lock_hash sibling n_src n_dst tmp
  if _path_has_symlink "$TARGET" "$dst"; then
    warnings+=("$rel: path traverses a symlink; not written, no file touched")
    return
  fi
  kit_hash="$(_rules_prefix_hash "$src")"
  target_hash="$(_rules_prefix_hash "$dst")"
  lock_hash="$(lock_get "$rel" body_sha256)"
  sibling="$dst.dev-workflow-kit-new"

  if [[ -n "$lock_hash" ]]; then
    if [[ "$target_hash" == "$lock_hash" && "$kit_hash" == "$target_hash" ]]; then
      # Kit part untouched since the last sync AND the kit hasn't changed:
      # nothing to do (the user's suffix is theirs, never considered).
      up_to_date+=("$rel")
    elif [[ "$target_hash" == "$lock_hash" ]]; then
      # Kit part changed, the user's prefix untouched: replace the prefix
      # with the kit's current one, preserve the suffix byte-for-byte.
      n_src="$(grep -n -m1 -E "$_RULES_MARKER" "$src" | cut -d: -f1)"
      n_dst="$(grep -n -m1 -E "$_RULES_MARKER" "$dst" | cut -d: -f1)"
      tmp="$(mktemp)" || { warnings+=("could not create a temp file to update $rel"); return; }
      if { head -n "$n_src" "$src"; tail -n "+$((n_dst + 1))" "$dst"; } > "$tmp" \
          && cp "$tmp" "$dst"; then
        rm -f "$tmp"
        updated_body+=("$rel")
        lock_set "$rel" body_sha256 "$kit_hash"
      else
        rm -f "$tmp"
        warnings+=("could not update $rel")
      fi
    else
      # The kit-authored part above the marker was edited since the last
      # sync: the file is the project's now — frozen, sibling offered.
      _park_sibling "$src" "$sibling" "$rel" "was locally customized in its kit-authored part (above '## Project rules')"
    fi
  else
    # Bootstrap (no lock entry): conservative — a target whose kit prefix
    # already matches is just baselined; a diverged one is never overwritten
    # and records nothing (it stays flagged as needing attention rather than
    # being baselined as "matching" something it doesn't).
    if [[ "$target_hash" == "$kit_hash" ]]; then
      up_to_date+=("$rel")
      lock_set "$rel" body_sha256 "$kit_hash"
    else
      n_src="$(grep -n -m1 -E "$_RULES_MARKER" "$src" | cut -d: -f1)"
      n_dst="$(grep -n -m1 -E "$_RULES_MARKER" "$dst" | cut -d: -f1)"
      _park_sibling "$src" "$sibling" "$rel" "$(_bootstrap_reason "$(_diff_summary <(head -n "$n_src" "$src") <(head -n "$n_dst" "$dst")) (kit-authored part, above '## Project rules')")"
    fi
  fi
}

# update_convention_whole SRC DST REL : whole-file sync for
# CONVENTIONS.cpp.md, CONVENTIONS.cpp23.md and CONVENTIONS.python.md
# (all 100% kit-authored, no user-append zone — CONVENTIONS.cpp.md's
# closing note tells the adopting project to merge it into its own
# CONVENTIONS.md instead) and for a CONVENTIONS.md / RULES.md without a
# `## Project rules` marker (no reliable split point — the whole file is the
# comparison unit). Same three-way logic as the agents' body sync.
update_convention_whole() {
  local src="$1" dst="$2" rel="$3"
  update_body_3way "$src" "$dst" "$rel" _raw_hash
  [[ $BODY_UPDATED -eq 1 ]] && updated_body+=("$rel")
  [[ $BODY_CURRENT -eq 1 ]] && up_to_date+=("$rel")
}

# update_rules_conventions : the --update step for the six kit-authored
# rule/convention files — run after the agent/skill/hook sync, before the
# summary. Only files ALREADY present in the target are synced: --update
# never creates any of them.
update_rules_conventions() {
  local rel src dst hash_cmd
  for rel in "${RULES_KEYS[@]}"; do
    src="$KIT_DIR/workflow/templates/$rel"
    dst="$TARGET/$rel"
    [[ -f "$src" ]] || continue
    if [[ $MIGRATE -eq 1 ]]; then
      hash_cmd="$(p3_unit_for "$rel" "$src" "$dst")"
      p3_classify "$rel" "$src" "$dst" "$LOCK_FILE" "$hash_cmd"
      case "$P3_STATE" in
        customized) p3_mark_shadow "$rel"; continue ;;
        missing)    p3_prune_orphan "$rel" "$dst"; continue ;;
        ambiguous)  p3_skip_ambiguous "$rel"; continue ;;
        new)
          # Documented exception: --update never creates rule files (D29);
          # the new-in-kit row installs only files the install path owns.
          MIGRATION_REPORT+=("$rel: new → not installed (--update never creates rule files); no file touched")
          continue ;;
      esac
    fi
    # A customized shadow stays out of the auto-sync set in every mode.
    if [[ "$(lock_get "$rel" customized)" == true || "$(lock_get "$rel" auto_sync)" == false ]]; then
      continue
    fi
    [[ -f "$dst" ]] || continue
    if grep -q -E "$_RULES_MARKER" "$src" && grep -q -E "$_RULES_MARKER" "$dst"; then
      update_convention_split "$src" "$dst" "$rel"
    else
      # No reliable split point (old install without the marker, a
      # user-deleted marker, or a kit source missing it): whole-file logic.
      update_convention_whole "$src" "$dst" "$rel"
    fi
  done
}

# _under_dir PATH DIR : a plain textual prefix test — PATH must start with
# DIR and continue with "/" (so a sibling like DIR-evil is refused), and no
# ".." may appear in PATH. It works on the strings as built, not on
# canonicalized paths (no realpath): it is a second guard on top of
# _lock_key_kind, which already rejects every key that could escape.
_under_dir() {
  [[ "$1" == "$2"/* && "$1" != *..* ]]
}

# _path_has_symlink BASE DST : true (exit 0) when DST lies under BASE and any
# existing component below BASE — each directory on the way down, and DST
# itself — is a symlink. cp/mv/rm follow such a link, so a lock-derived path
# through one could act on a file outside the project: every mutating use of
# a lock-derived path is guarded by this, and a refusal touches nothing. DST
# outside BASE also counts as refused. BASE itself is the trust root and is
# not inspected (a project may sit behind a symlinked directory). A pure
# string walk over the components, no realpath.
# Decision: a symlinked $TARGET/.opencode is NOT a per-path refusal. Project
# install and --update exit non-zero before any write when it is one (the
# check after the LOCK_FILE setup), so the lock is never written through it.
# The walk below .opencode stays as described above.
_path_has_symlink() {
  local base="$1" dst="$2" p rest part
  [[ "$dst" == "$base"/* ]] || return 0
  p="$base"; rest="${dst#"$base"/}"
  while [[ -n "$rest" ]]; do
    part="${rest%%/*}"
    p="$p/$part"
    [[ -L "$p" ]] && return 0
    [[ "$rest" == */* ]] || break
    rest="${rest#*/}"
  done
  return 1
}

# _ensure_backup_dir : create the timestamped backup dir on first use (one
# per run, under the lock's directory). Non-zero when it cannot be created.
_ensure_backup_dir() {
  if [[ -z "$BACKUP_DIR" ]]; then
    BACKUP_DIR="$(dirname "$LOCK_FILE")/dev-workflow-kit-backup/$(date -u +%Y%m%dT%H%M%SZ)"
  fi
  mkdir -p "$BACKUP_DIR" 2>/dev/null || { BACKUP_DIR=""; return 1; }
}

# _prune_key KEY : drop KEY from the lock, its entry kept in the backup dir.
# Never touches a file. Non-zero (and a warning) when the key cannot be dropped.
_prune_key() {
  # The archived entry is best-effort: an unwritable backup dir must not keep
  # an orphan the user cannot clear, so the prune itself never depends on it.
  if _ensure_backup_dir; then
    jq -c --arg k "$1" '{key: $k, entry: .files[$k]}' "$LOCK_FILE" >> "$BACKUP_DIR/lock-entries.jsonl" 2>/dev/null \
      || warnings+=("could not archive the lock entry of $1")
  else
    warnings+=("could not create the backup dir — the lock entry of $1 is not archived (the key is still pruned)")
  fi
  lock_del "$1"
}

# update_orphans : --update step for files the kit no longer ships. Walks the
# lock's agent/ and skill/ keys whose components this run syncs and looks for
# a kit source. The lock entry is the only proof of kit origin, so nothing
# without one is touched:
#   - a deployed file behind an orphan key is COPIED to a timestamped backup
#     dir under the lock's directory, then deleted, and its key dropped
#     (reported under "Removed");
#   - an orphan key with no deployed file is pruned (reported under "Pruned");
#     its lock entry is kept in the backup dir as lock-entries.jsonl.
# A legacy skill key with no kit source is backed up and pruned by the generic
# branch below on the next --update.
update_orphans() {
  local key kind src dst base
  local -a keys=()
  [[ $LOCK_OK -eq 1 ]] || return 0
  # NUL-separated: a key may contain a newline, which line-based reads would split.
  while IFS= read -r -d '' key; do
    [[ -n "$key" ]] && keys+=("$key")
  done < <(jq -j '.files | keys[] | ., "\u0000"' "$LOCK_FILE" 2>/dev/null || true)
  for key in "${keys[@]}"; do
    kind="$(_lock_key_kind "$key")"
    case "$kind" in
      rules) continue ;;   # kit-authored rule files: update_rules_conventions owns them
      hook) continue ;;    # the git hook is not under .opencode/: sync_hook owns it, never removed here
      none)
        _prune_key "$key" && pruned_keys+=("$key — out-of-pattern lock key (not a kit path); no file touched")
        continue ;;
      agent)
        [[ $U_WF -eq 1 || ($GLOBAL_MODE -eq 1 && $U_ROSTER -eq 1) ]] || continue
        src="$AGENT_SRC_DIR/${key#agent/}"; base="$AGENT_DST_DIR"; dst="$base/${key#agent/}" ;;
      skill)
        [[ $U_WF -eq 1 && $GLOBAL_MODE -eq 0 ]] || continue
        src="$KIT_DIR/workflow/skill/${key#skill/}"; base="$TARGET/.opencode"; dst="$base/$key" ;;
      command)
        src="$COMMAND_SRC_DIR/${key#command/}"; base="$COMMAND_DST_DIR"; dst="$base/${key#command/}" ;;
    esac
    [[ -e "$src" ]] && continue
    if ! _under_dir "$dst" "$base"; then
      _prune_key "$key" && pruned_keys+=("$key — path escapes its directory; no file touched")
      continue
    fi
    if _path_has_symlink "$TARGET" "$dst"; then
      _prune_key "$key" && pruned_keys+=("$key — path traverses a symlink; no file touched")
      continue
    fi
    if [[ ! -e "$dst" ]]; then
      _prune_key "$key" && pruned_keys+=("$key — kit no longer ships it, no deployed file")
      [[ $MIGRATE -eq 1 ]] && MIGRATION_REPORT+=("$key: missing → orphan: kit source gone, no deployed file; lock entry archived, key pruned")
      continue
    fi
    # Deployed orphan: copy to the backup first; remove the file only when the
    # copy succeeded. A failed backup keeps the file and still drops the key,
    # so no orphan is left that --update cannot clear.
    if _ensure_backup_dir && mkdir -p "$BACKUP_DIR/$(dirname "$key")" 2>/dev/null \
        && cp "$dst" "$BACKUP_DIR/$key" 2>/dev/null && rm -f "$dst"; then
      _prune_key "$key" && removed_orphans+=("$key")
      [[ $MIGRATE -eq 1 ]] && MIGRATION_REPORT+=("$key: missing → orphan: kit source gone; deployed file backed up, removed, key pruned")
    else
      _prune_key "$key" && warnings+=("$key: backup failed — deployed file LEFT IN PLACE, no longer tracked (remove it by hand)")
      [[ $MIGRATE -eq 1 ]] && MIGRATION_REPORT+=("$key: missing → orphan: kit source gone; backup FAILED, file left in place, key pruned")
    fi
  done
}

# --- P3 §3.6 migration machinery (opt-in) ----------------------------------
# One classifier and one action per state. Nothing here runs during a plain
# install, --update or --doctor: --migrate enables the table on --update and
# --check previews it read-only. That gate is what keeps the migration from
# touching a real config before the owner's re-injection step.

# p3_classify REL SRC DST LOCK HASH_CMD : lock × presence × customization
# classifier for one managed file. HASH_CMD is the kit's comparison unit
# (_body_hash for agents/skills/commands, _raw_hash or _rules_prefix_hash for
# rule files — see the unit table above). Sets:
#   P3_STATE     new|untouched|convergent|customized|missing|ambiguous
#   P3_BASELINE  recorded body_sha256 ("" when absent)
#   P3_DEPLOYED  hash of the deployed file ("" when absent/unreadable)
#   P3_KIT_HASH  hash of the kit source ("" when absent)
#   P3_FLAG      the lock's "customized" field ("" when absent)
# Only an exact match to a table row is accepted. Anything else — an invalid
# key, a diverged file with no baseline, an unmanaged file already on disk —
# is ambiguous: report + skip, never guess.
p3_classify() {
  local rel="$1" src="$2" dst="$3" lock="$4" hash_cmd="$5"
  local has_key
  P3_STATE=ambiguous
  P3_BASELINE=""; P3_DEPLOYED=""; P3_KIT_HASH=""; P3_FLAG=""
  [[ -f "$lock" ]] || return 0
  [[ "$(_lock_key_kind "$rel")" != none ]] || return 0
  has_key="$(jq -r --arg k "$rel" \
    'if (.files | type == "object") and (.files | has($k)) then "1" else "0" end' \
    "$lock" 2>/dev/null || echo 0)"
  P3_BASELINE="$(jq -r --arg k "$rel" '.files[$k].body_sha256 // ""' "$lock" 2>/dev/null || true)"
  P3_FLAG="$(jq -r --arg k "$rel" '.files[$k].customized // ""' "$lock" 2>/dev/null || true)"
  [[ -f "$dst" ]] && P3_DEPLOYED="$("$hash_cmd" "$dst")"
  [[ -f "$src" ]] && P3_KIT_HASH="$("$hash_cmd" "$src")"
  if [[ "$P3_FLAG" == true ]]; then
    # A declared shadow stays a shadow whatever the hashes say now: it was
    # removed from the auto-sync set and nothing overwrites it (OD-7).
    if [[ -f "$dst" ]]; then P3_STATE=customized; else P3_STATE=missing; fi
    return 0
  fi
  if [[ "$has_key" != 1 ]]; then
    [[ -f "$dst" ]] && P3_STATE=ambiguous || P3_STATE=new
    return 0
  fi
  # A key with no deployed file (or no kit source) is the orphan row: the
  # lock entry is the only proof of kit origin, so the backup/prune path owns it.
  if [[ ! -f "$dst" || ! -f "$src" ]]; then P3_STATE=missing; return 0; fi
  [[ -n "$P3_BASELINE" && -n "$P3_DEPLOYED" && -n "$P3_KIT_HASH" ]] || return 0
  if [[ "$P3_DEPLOYED" == "$P3_BASELINE" ]]; then
    P3_STATE=untouched
  elif [[ "$P3_DEPLOYED" == "$P3_KIT_HASH" ]]; then
    P3_STATE=convergent
  else
    P3_STATE=customized
  fi
}

# p3_action STATE : the prescribed action text for a classifier result.
p3_action() {
  case "$1" in
    new)         echo "install + baseline (fresh adoption)" ;;
    untouched)   echo "regenerate in place + re-baseline (now served globally / updated)" ;;
    convergent)  echo "adopt: re-baseline (the edit converged with the current kit)" ;;
    customized)  echo "keep the customized copy as a shadow (customized:true, auto_sync:false), nothing overwritten" ;;
    missing)     echo "orphan: back up the lock entry + prune the key, never recreate over a deliberate deletion" ;;
    ambiguous)   echo "FAIL-CLOSED: unclassifiable — report + skip, no file touched" ;;
    *)           echo "unknown state — report + skip" ;;
  esac
}

# p3_unit_for REL SRC DST : the comparison unit for this file, named exactly
# as in the unit table (a new file kind must pick its unit there first).
p3_unit_for() {
  local rel="$1" src="$2" dst="$3"
  if [[ "$(_lock_key_kind "$rel")" == rules ]]; then
    if [[ "$rel" == CONVENTIONS.md || "$rel" == RULES.md ]] \
        && grep -q -E "$_RULES_MARKER" "$src" 2>/dev/null \
        && [[ -f "$dst" ]] && grep -q -E "$_RULES_MARKER" "$dst" 2>/dev/null; then
      echo _rules_prefix_hash
    else
      echo _raw_hash
    fi
  else
    echo _body_hash
  fi
}

# p3_mark_shadow REL : customized always wins (OD-7). No file is written;
# the lock flag removes the key from the auto-sync set and --doctor reports
# the skew on every later run.
p3_mark_shadow() {
  local rel="$1"
  lock_set "$rel" customized true
  lock_set "$rel" auto_sync false
  MIGRATION_REPORT+=("$rel: customized → shadow kept; lock customized:true + auto_sync:false (excluded from auto-sync); --doctor flags shadows global v$KIT_VERSION")
}

# p3_prune_orphan REL DST : missing-file row. A deployed file is preserved in
# the backup dir before removal (the kit source is gone); a missing file is
# never recreated. The lock entry is archived by _prune_key.
p3_prune_orphan() {
  local rel="$1" dst="$2"
  if [[ -f "$dst" ]] && ! _path_has_symlink "$TARGET" "$dst"; then
    if _ensure_backup_dir && mkdir -p "$BACKUP_DIR/$(dirname "$rel")" 2>/dev/null \
        && cp "$dst" "$BACKUP_DIR/$rel" 2>/dev/null && rm -f "$dst"; then
      _prune_key "$rel"
      MIGRATION_REPORT+=("$rel: missing → orphan: deployed file backed up to $BACKUP_DIR/$rel and removed; key pruned")
      return 0
    fi
  fi
  if _prune_key "$rel"; then
    MIGRATION_REPORT+=("$rel: missing → orphan: lock entry archived, key pruned, no file recreated")
  else
    MIGRATION_REPORT+=("$rel: missing → orphan: COULD NOT prune the key (reported; no file recreated)")
  fi
}

# p3_skip_ambiguous REL : the fail-closed row — reported, skipped, no write.
p3_skip_ambiguous() {
  MIGRATION_REPORT+=("$1: AMBIGUOUS → unclassifiable, skipped, no file touched")
  MIGRATION_AMBIGUOUS=1
}

# p3_sync_managed SRC DST REL HAS_MODEL AGENT : the --update entry point for
# one managed file with the migration table enabled. The three exceptional
# states are handled here; new/untouched/convergent go through the existing
# sync, which installs/regenerates/re-baselines with the kit's own machinery.
p3_sync_managed() {
  local src="$1" dst="$2" rel="$3" has_model="$4" agent="$5"
  local hash_cmd outcome="done"
  hash_cmd="$(p3_unit_for "$rel" "$src" "$dst")"
  p3_classify "$rel" "$src" "$dst" "$LOCK_FILE" "$hash_cmd"
  case "$P3_STATE" in
    customized) p3_mark_shadow "$rel"; return 0 ;;
    missing)    p3_prune_orphan "$rel" "$dst"; return 0 ;;
    ambiguous)  p3_skip_ambiguous "$rel"; return 0 ;;
  esac
  update_sync_managed "$src" "$dst" "$rel" "$has_model" "$agent"
  if [[ " ${updated_body[*]} " == *" $rel "* ]]; then
    outcome="regenerated"
  elif [[ " ${copied[*]} " == *" $rel "* ]]; then
    outcome="installed"
  elif [[ " ${up_to_date[*]} " == *" $rel "* ]]; then
    outcome="already current, no write"
  elif [[ "$P3_STATE" == new && ! -f "$dst" ]]; then
    outcome="FAILED (see warnings)"
  fi
  MIGRATION_REPORT+=("$rel: $P3_STATE → $(p3_action "$P3_STATE") [$outcome]")
}

# p3_check : read-only classification report (--check). No lock init, no
# directory creation, no file write: the same classifier, previewed.
p3_check() {
  local rel src dst base kind hash_cmd ambiguous=0
  local -a keys=()
  echo "=== dev-workflow-kit: §3.6 classification (--check) for $TARGET ==="
  if [[ -f "$LOCK_FILE" ]]; then
    while IFS= read -r -d '' rel; do
      [[ -n "$rel" ]] && keys+=("$rel")
    done < <(jq -j '.files | keys[] | ., "\u0000"' "$LOCK_FILE" 2>/dev/null || true)
  fi
  for src in "$AGENT_SRC_DIR"/*.md; do
    [[ -e "$src" ]] || continue
    rel="agent/$(basename "$src")"
    [[ " ${keys[*]} " == *" $rel "* ]] || keys+=("$rel")
  done
  for rel in "${keys[@]}"; do
    kind="$(_lock_key_kind "$rel")"
    # The git hook is owned by sync_hook, not by the per-file state table.
    [[ "$kind" == hook ]] && continue
    case "$kind" in
      agent)   src="$AGENT_SRC_DIR/${rel#agent/}"; base="$AGENT_DST_DIR"; dst="$base/${rel#agent/}" ;;
      command) src="$COMMAND_SRC_DIR/${rel#command/}"; base="$COMMAND_DST_DIR"; dst="$base/${rel#command/}" ;;
      skill)   src="$KIT_DIR/workflow/skill/${rel#skill/}"; base="$TARGET/.opencode"; dst="$base/$rel" ;;
      rules)   src="$KIT_DIR/workflow/templates/$rel"; base="$TARGET"; dst="$base/$rel" ;;
      none)    printf '%s: ambiguous → %s\n' "$rel" "$(p3_action ambiguous)"; ambiguous=1; continue ;;
    esac
    hash_cmd="$(p3_unit_for "$rel" "$src" "$dst")"
    p3_classify "$rel" "$src" "$dst" "$LOCK_FILE" "$hash_cmd"
    printf '%s: %s → %s\n' "$rel" "$P3_STATE" "$(p3_action "$P3_STATE")"
    [[ "$P3_STATE" == ambiguous ]] && ambiguous=1
  done
  if [[ $ambiguous -eq 1 ]]; then
    echo "--check: unclassifiable state(s) — no file was touched; resolve them before --update --migrate."
    return 1
  fi
  echo "--check: every managed file classified; no writes."
  return 0
}

# p3_doctor_line REL : the doctor view of the same classifier. Drift is
# never silent: shadows and orphans are DRIFT, convergent adoptions INFO.
p3_doctor_line() {
  local rel="$1" kind src dst base hash_cmd
  kind="$(_lock_key_kind "$rel")"
  [[ "$kind" == hook || "$kind" == none ]] && return 0
  case "$kind" in
    agent)   src="$AGENT_SRC_DIR/${rel#agent/}"; base="$AGENT_DST_DIR"; dst="$base/${rel#agent/}" ;;
    command) src="$COMMAND_SRC_DIR/${rel#command/}"; base="$COMMAND_DST_DIR"; dst="$base/${rel#command/}" ;;
    skill)   src="$KIT_DIR/workflow/skill/${rel#skill/}"; base="$TARGET/.opencode"; dst="$base/$rel" ;;
    rules)   src="$KIT_DIR/workflow/templates/$rel"; base="$TARGET"; dst="$base/$rel" ;;
  esac
  hash_cmd="$(p3_unit_for "$rel" "$src" "$dst")"
  p3_classify "$rel" "$src" "$dst" "$LOCK_FILE" "$hash_cmd"
  case "$P3_STATE" in
    customized)
      _doc_drift "$rel: customized, shadows global v$KIT_VERSION — kept by OD-7; excluded from auto-sync, nothing overwrites it" ;;
    missing)
      _doc_drift "$rel: orphan — tracked file missing or kit source gone; --update --migrate backs up the lock entry and prunes the key (never silently recreates)" ;;
    convergent)
      _doc_info "$rel: convergent — body equals kit v$KIT_VERSION; --update adopts and re-baselines" ;;
    ambiguous)
      _doc_drift "$rel: unclassifiable state — the migration skips it; no file touched" ;;
  esac
}

# run_doctor : --doctor, the read-only drift report. Writes nothing — no lock
# init, no config-directory creation, no file touched. For every tracked file
# (the lock's agent/, skill/, command/ and rules/convention keys, plus each kit
# agent and core command of this mode) it checks: the file is present; a lock
# baseline exists; the body equals the kit body (injected keys stripped); the
# model:/variant:/family lines equal the effective value (overrides > models.json); no pending
# .dev-workflow-kit-new or -prev sibling; no orphan key. Project mode also
# reports a parked pre-commit.dev-workflow-kit. A hand-set line the overrides
# file already covers is INFO only. Exit 0 when clean, 1 on any drift — so a
# later step can gate on it.
_doc_drift() { DOCTOR_DRIFT+=("$1"); }
_doc_info() { DOCTOR_INFO+=("$1"); }
run_doctor() {
  local rel name src dst base kind fix why kit_hash dep_hash lock_hash sfx
  local em ev dm dv fam cur hooks hook_alt summary
  local -a keys=()
  if ! command -v jq >/dev/null 2>&1 || ! command -v shasum >/dev/null 2>&1; then
    echo "init: --doctor requires jq and shasum." >&2
    return 2
  fi
  if [[ $OVERRIDES_OK -eq 0 ]]; then
    _doc_drift "overrides file ${OVERRIDES_FILE#$TARGET/} is not a JSON object — no override applies until it is fixed"
  fi
  if [[ ! -f "$LOCK_FILE" ]]; then
    _doc_drift "no lock file ${LOCK_FILE#$TARGET/} — no baseline for any file (never installed, or a pre-lock install)"
  elif ! jq -e 'type == "object" and (.files | type == "object")' "$LOCK_FILE" >/dev/null 2>&1; then
    _doc_drift "lock file ${LOCK_FILE#$TARGET/} is not valid JSON — no baseline can be read"
  else
    # NUL-separated (see _update_orphans): newline-bearing keys stay whole.
    while IFS= read -r -d '' rel; do
      [[ -n "$rel" ]] && keys+=("$rel")
    done < <(jq -j '.files | keys[] | ., "\u0000"' "$LOCK_FILE" 2>/dev/null || true)
    local lock_kv
    lock_kv="$(jq -r '.kit_version // ""' "$LOCK_FILE" 2>/dev/null || true)"
    if [[ -n "$lock_kv" && -n "$KIT_VERSION" && "$lock_kv" != "$KIT_VERSION" ]]; then
      _doc_info "lock records kit v$lock_kv, this kit is v$KIT_VERSION — a --update is due"
    fi
  fi
  # Kit agents of this mode, even when the lock has no key for them (not deployed).
  for src in "$AGENT_SRC_DIR"/*.md; do
    [[ -e "$src" ]] || continue
    rel="agent/$(basename "$src")"
    [[ " ${keys[*]} " == *" $rel "* ]] || keys+=("$rel")
  done
  # Core command(s) of this mode, even when the lock has no key for them.
  # /dwk is excluded: it is a usage-component file rendered with kit paths,
  # not a core kit body (USAGE_FILES owns it, and only in global mode).
  rel="command/apprentice.md"
  [[ " ${keys[*]} " == *" $rel "* ]] || keys+=("$rel")

  local checked=0
  for rel in "${keys[@]}"; do
    checked=$((checked + 1))
    kind="$(_lock_key_kind "$rel")"
    # Classify BEFORE any path is built: an out-of-pattern key is reported and
    # never read from disk; --update clears it by pruning the key.
    if [[ "$kind" == none ]]; then
      _doc_drift "$rel: out-of-pattern lock key (not a kit path) — --update prunes the key; no file is read or touched"
      continue
    fi
    # The git hook is checked by the hook section below, not as a tracked file.
    [[ "$kind" == hook ]] && continue
    # P3 §3.6 view of this file: shadows, orphans and convergent adoptions
    # must never be silent. Read-only — the classifier writes nothing.
    p3_doctor_line "$rel"
    if [[ "$kind" == rules ]]; then
      src="$KIT_DIR/workflow/templates/$rel"; dst="$TARGET/$rel"
      if [[ ! -f "$src" ]]; then _doc_drift "$rel: orphan lock key — the kit no longer ships it"; continue; fi
      if [[ ! -f "$dst" ]]; then _doc_drift "$rel: tracked file missing — --update never creates rule files (a deliberate deletion stays deleted); --update --migrate reports an orphan and prunes the key"; continue; fi
      if grep -q -E "$_RULES_MARKER" "$src" && grep -q -E "$_RULES_MARKER" "$dst"; then
        kit_hash="$(_rules_prefix_hash "$src")"; dep_hash="$(_rules_prefix_hash "$dst")"
      else
        kit_hash="$(_raw_hash "$src")"; dep_hash="$(_raw_hash "$dst")"
      fi
      [[ "$dep_hash" == "$kit_hash" ]] || _doc_drift "$rel: kit-authored part differs from the kit (customized, or a stale kit version)"
      [[ -n "$(lock_get "$rel" body_sha256)" ]] || _doc_drift "$rel: no lock baseline"
      for sfx in dev-workflow-kit-new dev-workflow-kit-prev; do
        [[ -e "$dst.$sfx" ]] && _doc_drift "$rel: sibling $rel.$sfx present (pending manual merge or backup)"
      done
      continue
    fi
    if [[ "$kind" == agent ]]; then
      src="$AGENT_SRC_DIR/${rel#agent/}"; base="$AGENT_DST_DIR"; dst="$base/${rel#agent/}"
    elif [[ "$kind" == command ]]; then
      src="$COMMAND_SRC_DIR/${rel#command/}"; base="$COMMAND_DST_DIR"; dst="$base/${rel#command/}"
    else
      src="$KIT_DIR/workflow/skill/${rel#skill/}"; base="$TARGET/.opencode"; dst="$base/$rel"
    fi
    if [[ ! -f "$src" ]]; then
      _doc_drift "$rel: orphan lock key — --update drops the key; a deployed file is removed only after a successful backup"
      continue
    fi
    if ! _under_dir "$dst" "$base"; then
      _doc_drift "$rel: path escapes its directory — --update prunes the key; no file is read"
      continue
    fi
    if _path_has_symlink "$TARGET" "$dst"; then
      _doc_drift "$rel: path traverses a symlink — --update leaves it alone; no file is read"
      continue
    fi
    if [[ ! -f "$dst" ]]; then
      if [[ -n "$(lock_get "$rel" body_sha256)" ]]; then
        _doc_drift "$rel: tracked file missing — the lock records a baseline, so this may be a deliberate deletion; --update --migrate reports an orphan and prunes the key (never silently recreates)"
      else
        _doc_drift "$rel: not deployed (the kit ships it — --update installs it)"
      fi
      continue
    fi
    lock_hash="$(lock_get "$rel" body_sha256)"
    [[ -n "$lock_hash" ]] || _doc_drift "$rel: no lock baseline (--update would park a diverged body without a verdict of origin)"
    kit_hash="$(_body_hash "$src")"; dep_hash="$(_body_hash "$dst")"
    [[ "$dep_hash" == "$kit_hash" ]] || _doc_drift "$rel: body differs from the kit (locally customized, or a stale kit version)"
    for sfx in dev-workflow-kit-new dev-workflow-kit-prev; do
      [[ -e "$dst.$sfx" ]] && _doc_drift "$rel: sibling $(basename "$dst").$sfx present (pending manual merge or backup)"
    done
    if [[ "$kind" == agent && -f "$MODELS_JSON" ]]; then
      name="${rel#agent/}"; name="${name%.md}"
      em="$(models_json "$name" model)"; ev="$(models_json "$name" variant)"
      dm="$(_fm_value "$dst" model)"; dv="$(_fm_value "$dst" variant)"
      if [[ -n "$em" ]]; then
        if [[ "$dm" != "$em" || "$dv" != "$ev" ]]; then
          fix="--update reconciles it"
          [[ $OVERRIDES_OK -eq 1 ]] || fix="--update cannot reconcile it: the overrides file is unreadable"
          _doc_drift "$rel: deployed model '${dm:-<none>}'${dv:+ variant '$dv'} != effective '$em'${ev:+ variant '$ev'} (hand-set or stale — $fix)"
        elif [[ "$(lock_get "$rel" model)" != "$dm" ]]; then
          why="stale lock record — the value equals the models.json default"
          if _override_has "$name" model || _override_has "$name" variant; then
            why="the overrides file pins it"
          fi
          _doc_info "$rel: model/variant matches the effective value ($why)"
        fi
        fam="$(_family_for_model "$em")"
        cur="$(_fm_value "$dst" "# Model family")"
        [[ "$cur" == "${fam:+$fam.}" ]] || _doc_drift "$rel: '# Model family' line is '${cur:-<none>}', expected '${fam:-<none>}'"
      fi
    fi
  done

  # Usage component (global, §3.8): when the lock says enabled, each of its
  # files must be present and equal the kit copy (the /dwk command is compared
  # after the kit path is substituted, as usage_install writes it).
  if [[ $GLOBAL_MODE -eq 1 && -f "$LOCK_FILE" ]] && [[ "$(jq -r 'if has("usage_enabled") then (.usage_enabled|tostring) else "" end' "$LOCK_FILE" 2>/dev/null)" == "true" ]]; then
    for _pair in "${USAGE_FILES[@]}"; do
      _src="$KIT_DIR/${_pair%%|*}"; _rel="${_pair#*|}"; _dst="$TARGET/$_rel"
      if [[ ! -f "$_dst" ]]; then
        _doc_drift "$_rel: usage component file missing (--update restores it)"
      elif [[ "$_rel" == command/dwk.md ]]; then
        cmp -s <(_dwk_render "$_src") "$_dst" || _doc_drift "$_rel: differs from the kit (--update reconciles it)"
      else
        cmp -s "$_src" "$_dst" || _doc_drift "$_rel: differs from the kit (--update reconciles it)"
      fi
    done
  fi

  # Global mode: the generated roster artifacts must match models.json (the
  # same check the --global deploy gate runs; read-only here).
  local _rmsg=""
  if [[ $GLOBAL_MODE -eq 1 ]] && ! _rmsg="$(roster_build_check 2>&1)"; then
    _doc_drift "roster: generated roster artifacts differ from models.json — run roster/build.sh (the --global deploy refuses until then): ${_rmsg%%$'\n'*}"
  fi

  # PREAUTH.md is owner-managed (copy-if-absent at install, no lock key, no
  # auto-sync). Its state is informational: absence is NOT drift and no
  # --update repairs it — the owner copies the template or runs --global.
  if [[ $GLOBAL_MODE -eq 1 ]]; then
    if [[ -f "$TARGET/PREAUTH.md" ]]; then
      _doc_info "PREAUTH.md present (owner-managed; never auto-synced)"
    else
      _doc_info "PREAUTH.md absent: the standing pre-authorizations template is not installed (copy roster/templates/PREAUTH.md or run --global)"
    fi
  fi

  # Project mode: a parked pre-commit hook the kit installed beside a foreign one.
  if [[ $GLOBAL_MODE -eq 0 ]] && git -C "$TARGET" rev-parse --git-dir >/dev/null 2>&1; then
    hooks="$(git -C "$TARGET" rev-parse --git-path hooks)"
    [[ "$hooks" = /* ]] || hooks="$TARGET/$hooks"
    hook_alt="$hooks/pre-commit.dev-workflow-kit"
    if [[ -e "$hook_alt" ]]; then
      if cmp -s "$KIT_DIR/workflow/hooks/pre-commit.sh" "$hook_alt"; then
        summary="identical to the kit hook"
      else
        summary="$(_diff_summary "$KIT_DIR/workflow/hooks/pre-commit.sh" "$hook_alt")"
      fi
      _doc_drift "parked hook ${hook_alt#$TARGET/} ($summary) — Git does NOT run it; merge it by hand, then delete it"
    fi
  fi

  echo "=== dev-workflow-kit: doctor for $TARGET ==="
  echo "Checked: $checked tracked/kit file(s) (lock: ${LOCK_FILE#$TARGET/})"
  local d
  for d in "${DOCTOR_DRIFT[@]}"; do printf '  DRIFT %s\n' "$d"; done
  for d in "${DOCTOR_INFO[@]}"; do printf '  info  %s\n' "$d"; done
  if [[ ${#DOCTOR_DRIFT[@]} -eq 0 ]]; then
    echo "Clean: no drift."
    return 0
  fi
  local upd="./init.sh --update"
  [[ $GLOBAL_MODE -eq 1 ]] && upd+=" --global"
  echo "Drift: ${#DOCTOR_DRIFT[@]} item(s) — run '$upd' to reconcile what --update covers; see the lines above for the rest."
  return 1
}

if [[ $DOCTOR -eq 1 ]]; then
  run_doctor
  exit $?
fi

if [[ $CHECK -eq 1 ]]; then
  p3_check
  exit $?
fi

if [[ $UPDATE -eq 1 ]]; then
  # Which components does this --update sync? Priority: --only wins (used to
  # ADD a component later); else the lock's "components" array (recorded by
  # recent installs) — update respects what was installed; else (old lock
  # without the field) the mode default, i.e. today's behavior: every
  # already-installed kit-managed file is eligible.
  UPDATE_COMPONENTS=()
  if [[ $ONLY_GIVEN -eq 1 ]]; then
    UPDATE_COMPONENTS=("${ONLY_COMPONENTS[@]}")
  else
    while IFS= read -r _c; do
      [[ -n "$_c" ]] && UPDATE_COMPONENTS+=("$_c")
    done < <(jq -r 'if (.components | type) == "array" and (.components | length) > 0 then (.components | .[]) else empty end' "$LOCK_FILE" 2>/dev/null || true)
    if [[ ${#UPDATE_COMPONENTS[@]} -eq 0 ]]; then
      # Old lock without a components field: the mode default — today's
      # behavior, every already-installed kit-managed file is eligible.
      if [[ $GLOBAL_MODE -eq 1 ]]; then UPDATE_COMPONENTS=("roster"); else UPDATE_COMPONENTS=("workflow"); fi
    fi
  fi
  U_WF=0; U_ROSTER=0
  for _c in "${UPDATE_COMPONENTS[@]}"; do
    case "$_c" in
      workflow) U_WF=1 ;;
      roster) U_ROSTER=1 ;;
    esac
  done
  # The "never initialized" precondition only bites when the workflow or
  # roster component is being synced. In global mode the roster still needs
  # its agent/ directory; in project mode the five project agents retired at
  # P3, so the lock file is the proof of a prior install (not .opencode/agent/).
  if [[ $U_WF -eq 1 || $U_ROSTER -eq 1 ]]; then
    if [[ $GLOBAL_MODE -eq 1 && ! -d "$AGENT_DST_DIR" ]]; then
      echo "init: --update --global: '$TARGET' has no agent/ directory — run './init.sh --global' first." >&2
      exit 1
    elif [[ $GLOBAL_MODE -ne 1 && ! -f "$LOCK_FILE" ]]; then
      echo "init: --update: '$TARGET' was never initialized with dev-workflow-kit (lock file missing) — run plain init.sh first." >&2
      exit 1
    fi
  fi
  if ! command -v jq >/dev/null 2>&1 || ! command -v shasum >/dev/null 2>&1; then
    echo "init: --update requires jq and shasum (lock-file mechanism)." >&2
    exit 1
  fi
  # Version comparison up front (informational, never a prompt). The lock's
  # kit_version is read BEFORE lock_init: on a bootstrap (no lock yet) the
  # file created below must not be mistaken for a previous sync's version.
  # A pre-versioning lock (no kit_version key) reads as "unknown", never an
  # error. The version number is decided at delivery (owner ruling
  # 2026-11-27): VERSION holds the last DELIVERED version while the CHANGELOG
  # accumulates under [Unreleased], so a deployed lock may legitimately record
  # a HIGHER number than VERSION — the config was synced to unreleased kit
  # work. That case is reported as such, never as a downgrade.
  LOCK_KIT_VERSION=""
  LOCK_AHEAD=0
  [[ -f "$LOCK_FILE" ]] && LOCK_KIT_VERSION="$(jq -r '.kit_version // ""' "$LOCK_FILE" 2>/dev/null || true)"
  if [[ -n "$KIT_VERSION" && -n "$LOCK_KIT_VERSION" ]]; then
    if _version_gt "$LOCK_KIT_VERSION" "$KIT_VERSION"; then
      LOCK_AHEAD=1
      echo "project synced to unreleased kit work — last delivered v$KIT_VERSION (lock records v$LOCK_KIT_VERSION)"
    else
      echo "kit v$KIT_VERSION — project last synced at v$LOCK_KIT_VERSION"
    fi
  elif [[ -n "$KIT_VERSION" ]]; then
    echo "kit v$KIT_VERSION — pre-versioning lock: last sync unknown"
  elif [[ -n "$LOCK_KIT_VERSION" ]]; then
    echo "kit version unknown (VERSION file missing) — project last synced at v$LOCK_KIT_VERSION"
  else
    echo "kit version unknown (VERSION file missing) — pre-versioning lock: last sync unknown"
  fi
  lock_init || true
  MODELS_OK=1
  [[ -f "$MODELS_JSON" ]] || { MODELS_OK=0; warnings+=("kit models.json not found — model/variant defaults not refreshed"); }

  # --only with --update: union the requested components into the lock's
  # "components" array (adding a component later must not drop the ones
  # already recorded).
  if [[ $ONLY_GIVEN -eq 1 ]]; then
    lock_union_components "${ONLY_COMPONENTS[@]}"
  fi

  # Core /apprentice command: synced in BOTH modes, never gated on the usage
  # component or --only selection (same body-hash/3-way contract as the skill).
  if [[ $MIGRATE -eq 1 ]]; then
    p3_sync_managed "$COMMAND_SRC_DIR/apprentice.md" "$COMMAND_DST_DIR/apprentice.md" "command/apprentice.md" 0 ""
  else
    update_sync_managed "$COMMAND_SRC_DIR/apprentice.md" "$COMMAND_DST_DIR/apprentice.md" "command/apprentice.md" 0 ""
  fi

  if [[ $U_WF -eq 1 || ($GLOBAL_MODE -eq 1 && $U_ROSTER -eq 1) ]]; then
    shopt -s nullglob
    for src in "$AGENT_SRC_DIR"/*.md; do
      name="$(basename "$src" .md)"
      if [[ $MIGRATE -eq 1 ]]; then
        p3_sync_managed "$src" "$AGENT_DST_DIR/$(basename "$src")" "agent/$(basename "$src")" 1 "$name"
      else
        update_sync_managed "$src" "$AGENT_DST_DIR/$(basename "$src")" "agent/$(basename "$src")" 1 "$name"
      fi
    done
    shopt -u nullglob
  fi
  if [[ $GLOBAL_MODE -eq 1 ]]; then
    # Roster agents only — the config directory has no skill/hook/rules.
    warn_shadowed_agents
  else
    if [[ $U_WF -eq 1 ]]; then
      if [[ $MIGRATE -eq 1 ]]; then
        p3_sync_managed "$KIT_DIR/workflow/skill/dev-workflow/SKILL.md" "$TARGET/.opencode/skill/dev-workflow/SKILL.md" "skill/dev-workflow/SKILL.md" 0 ""
      else
        update_sync_managed "$KIT_DIR/workflow/skill/dev-workflow/SKILL.md" "$TARGET/.opencode/skill/dev-workflow/SKILL.md" "skill/dev-workflow/SKILL.md" 0 ""
      fi
      sync_hook

      # Kit-authored rule/convention files — same "ours vs theirs" sync as the
      # agents, for files that already exist in the target (never created).
      update_rules_conventions
    fi
  fi
  # Usage component (global --update): follow the lock's recorded choice.
  # --no-usage removes it and records false; a lock with usage_enabled=true is
  # re-synced; an absent flag (a pre-usage install) is left alone.
  if [[ $GLOBAL_MODE -eq 1 ]]; then
    _uflag="$(jq -r 'if has("usage_enabled") then (.usage_enabled|tostring) else "" end' "$LOCK_FILE" 2>/dev/null || true)"
    if [[ $NO_USAGE -eq 1 ]]; then
      usage_remove && usage_lock_flag false
    elif [[ "$_uflag" == "true" ]]; then
      usage_install
    fi
  fi
  update_orphans

  echo ""
  echo "=== dev-workflow-kit: update summary for $TARGET ==="
  echo "Components synced: ${UPDATE_COMPONENTS[*]}"
  if [[ ${#updated_body[@]} -gt 0 ]]; then
    echo "Updated (body):"
    printf '  + %s\n' "${updated_body[@]}"
  fi
  if [[ ${#updated_model[@]} -gt 0 ]]; then
    echo "Updated (model):"
    printf '  ~ %s\n' "${updated_model[@]}"
  fi
  if [[ ${#copied[@]} -gt 0 ]]; then
    echo "Installed (new):"
    printf '  + %s\n' "${copied[@]}"
  fi
  if [[ ${#up_to_date[@]} -gt 0 ]]; then
    echo "Up to date:"
    printf '  = %s\n' "${up_to_date[@]}"
  fi
  if [[ ${#migrated[@]} -gt 0 ]]; then
    echo "Migrated (hand-set model/variant moved to $(basename "$OVERRIDES_FILE")):"
    printf '  > %s\n' "${migrated[@]}"
  fi
  if [[ ${#pruned_siblings[@]} -gt 0 ]]; then
    echo "Removed stale sibling (kit body matches again):"
    printf '  - %s\n' "${pruned_siblings[@]}"
  fi
  if [[ ${#removed_orphans[@]} -gt 0 ]]; then
    echo "Removed (kit no longer ships them; origin proven by the lock; copies in $BACKUP_DIR):"
    printf '  - %s\n' "${removed_orphans[@]}"
  fi
  if [[ ${#pruned_keys[@]} -gt 0 ]]; then
    if [[ -n "$BACKUP_DIR" ]]; then
      echo "Pruned from the lock (entries kept in $BACKUP_DIR/lock-entries.jsonl):"
    else
      echo "Pruned from the lock (entries not archived — no backup dir could be created):"
    fi
    printf '  - %s\n' "${pruned_keys[@]}"
  fi
  if [[ ${#manual_merge[@]} -gt 0 ]]; then
    echo "Needs manual merge (customization preserved):"
    printf '  ! %s\n' "${manual_merge[@]}"
  fi
  if [[ ${#warnings[@]} -gt 0 ]]; then
    echo "WARNING:"
    printf '  ! %s\n' "${warnings[@]}"
  fi
  if [[ ${#MIGRATION_REPORT[@]} -gt 0 ]]; then
    echo "§3.6 migration (state → action):"
    printf '  - %s\n' "${MIGRATION_REPORT[@]}"
  fi
  # Closing version line: "now at" when this run synced at least one file or
  # rewrote the lock (baselines, model records, bootstrap creation);
  # "already at" otherwise.
  if [[ -n "$KIT_VERSION" ]]; then
    if [[ $LOCK_AHEAD -eq 1 ]]; then
      # The lock recorded unreleased kit work ahead of this (last delivered)
      # VERSION: the sync ran at v$KIT_VERSION, but the config was already at
      # a higher unreleased number — say so, never claim a downgrade.
      echo "at v$KIT_VERSION (last delivered) — lock records unreleased v$LOCK_KIT_VERSION"
    elif [[ ${#updated_body[@]} -gt 0 || ${#updated_model[@]} -gt 0 || ${#copied[@]} -gt 0 || ${#removed_orphans[@]} -gt 0 || ${#migrated[@]} -gt 0 || ${#pruned_siblings[@]} -gt 0 || $LOCK_WRITTEN -eq 1 ]]; then
      echo "now at v$KIT_VERSION"
    else
      echo "already at v$KIT_VERSION"
    fi
  else
    echo "kit version unknown (VERSION file missing)"
  fi
  if [[ $GLOBAL_MODE -eq 1 ]]; then
    echo "Done. Global roster synced into $TARGET (lock: ${LOCK_FILE#$TARGET/})."
  else
    echo "Done. Project-state files (dev-workflow.json, TODO.md, SPEC.md, INPROGRESS.md, CHANGELOG.md, DESIGNS.md) are never touched by --update. Commit ${LOCK_FILE#$TARGET/} so updates stay deterministic across machines and CI."
  fi
  if [[ $MIGRATE -eq 1 && $MIGRATION_AMBIGUOUS -eq 1 ]]; then
    echo "init: --migrate: unclassifiable state(s) were skipped — fail-closed; no ambiguous file was touched. Resolve the reported cases and re-run." >&2
    exit 1
  fi
  exit 0
fi

# Agents: synced — project pipeline agents into .opencode/agent/ (project
# mode, workflow component), or the session roster into the config directory
# (global mode, roster component). Gated on the run's component selection:
# an --only selection that excludes both components skips the agent loop.
if [[ $HAS_WF -eq 1 || $HAS_ROSTER -eq 1 ]]; then
  shopt -s nullglob
  for src in "$AGENT_SRC_DIR"/*.md; do
    name="$(basename "$src" .md)"
    dst="$AGENT_DST_DIR/$(basename "$src")"
    existed=0; [[ -f "$dst" ]] && existed=1
    copy_sync "$src" "$dst" "agent/$(basename "$src")"
    if [[ $existed -eq 0 && -f "$dst" ]]; then
      fresh_agents+=("$name")
    fi
  done
  shopt -u nullglob
fi
# Core /apprentice command: installed in BOTH modes, independent of the usage
# component and --only selection; same copy_sync contract as the skill (a
# local customization is never silently overwritten).
# NOTE: command delivery is per-file (apprentice only); a second core command means extending the install/update/lock/doctor sites + self_check entries (or looping over command/*.md sources).
copy_sync "$COMMAND_SRC_DIR/apprentice.md" "$COMMAND_DST_DIR/apprentice.md" "command/apprentice.md"
# Standing pre-authorizations (global only): copy-if-absent, owner-managed.
# Plain --update exits above, before this install block, and PREAUTH.md has no
# lock key or other copy on the update path — so --update cannot stomp it.
if [[ $GLOBAL_MODE -eq 1 ]]; then
  preauth_install
fi
if [[ $GLOBAL_MODE -eq 0 ]]; then
  if [[ $HAS_WF -eq 1 ]]; then
    copy_sync "$KIT_DIR/workflow/skill/dev-workflow/SKILL.md" "$TARGET/.opencode/skill/dev-workflow/SKILL.md" "skill/dev-workflow/SKILL.md"
  
    # Hook pre-commit (shared with --update; see sync_hook)
    sync_hook
  
    # Templates + project config: only if absent
    dw_fresh=0
    if [[ ! -f "$TARGET/dev-workflow.json" ]]; then dw_fresh=1; fi
    COMPANIONS_ENABLE=1
    COMPANIONS_SOURCES=0
    if [[ -n $COMPANIONS_FLAG && $dw_fresh -eq 0 ]]; then
      warnings+=("--companions=$COMPANIONS_FLAG ignored: an existing dev-workflow.json was kept (the installer never overwrites it)")
    elif [[ $dw_fresh -eq 1 && -n $COMPANIONS_FLAG ]]; then
      # Explicit flag: detection and prompt skipped entirely.
      if [[ $COMPANIONS_FLAG == on ]]; then COMPANIONS_ENABLE=1; else COMPANIONS_ENABLE=0; fi
    elif [[ $dw_fresh -eq 1 ]]; then
      # Scan the pristine target BEFORE the template copies land.
      companions_scan "$TARGET"
      companions_decide
    fi
    copy_if_absent "$KIT_DIR/workflow/templates/dev-workflow.json" "$TARGET/dev-workflow.json" "dev-workflow.json"
    for t in TODO.md SPEC.md INPROGRESS.md CHANGELOG.md DESIGNS.md CONVENTIONS.md; do
      copy_if_absent "$KIT_DIR/workflow/templates/$t" "$TARGET/$t" "$t"
    done
    # Apply a disable decision to the FRESH copy only (dw_fresh guards it — an
    # existing dev-workflow.json is never touched, in any mode). Every outcome
    # echoes what was configured, why, and the lever to change it.
    if [[ $dw_fresh -eq 1 && $COMPANIONS_ENABLE -eq 0 ]]; then
      if companions_set_off "$TARGET/dev-workflow.json"; then
        if [[ $COMPANIONS_FLAG == off ]]; then
          echo '  ~ companions: disabled (--companions=off)'
        elif [[ -t 0 ]]; then
          echo '  ~ companions: disabled — user choice'
        else
          echo "  ! companions: disabled — pre-existing repo ($COMPANIONS_SOURCES source file(s), no companion .md), no TTY to ask"
        fi
        echo '    re-enable: edit dev-workflow.json to "companions": { "enabled": true } (the --companions flag only applies at first install)'
      else
        warnings+=("could not set companions.enabled=false in the freshly copied dev-workflow.json — left as the template (enabled: true)")
      fi
    elif [[ $dw_fresh -eq 1 && $COMPANIONS_FLAG == on ]]; then
      echo '  = companions: enabled (--companions=on)'
      echo '    change: edit "companions": { "enabled": false } in dev-workflow.json (the --companions flag only applies at first install)'
    fi
  
    # RULES.md is opt-in (with a flag/prompt, unlike CONVENTIONS.cpp.md,
    # CONVENTIONS.cpp23.md and CONVENTIONS.python.md which stay
    # manual-copy-only): --with-rules
    # forces it on; with a TTY an
    # interactive y/N prompt asks (default No); otherwise (CI, piped stdin) it is
    # skipped with a warning. Same copy_if_absent semantics as the other
    # templates: never overwrite.
    if [[ $WITH_RULES -eq 1 ]]; then
      copy_if_absent "$KIT_DIR/workflow/templates/RULES.md" "$TARGET/RULES.md" "RULES.md"
    elif [[ -t 0 ]]; then
      read -r -p "Include RULES.md — Power-of-10-inspired safety rules with a justified-deviation protocol? [y/N] " ans
      case "$ans" in
        y|Y|yes|Yes|YES) copy_if_absent "$KIT_DIR/workflow/templates/RULES.md" "$TARGET/RULES.md" "RULES.md" ;;
      esac
    else
      warnings+=("RULES.md not installed (no TTY to ask, --with-rules not passed) — pass --with-rules or copy workflow/templates/RULES.md manually to opt in")
    fi
  fi # HAS_WF — the skill, hook, templates and dev-workflow.json all belong
     # to the workflow component; without it this whole block is skipped.
fi

# Model injection (step A) + availability check (step B) — see file header.
if [[ ${#fresh_agents[@]} -gt 0 ]]; then
  if ! command -v jq >/dev/null 2>&1 || [[ ! -f "$MODELS_JSON" ]]; then
    warnings+=("jq or kit models.json unavailable, skipping model injection and availability check for: ${fresh_agents[*]}")
  else
    if ! command -v opencode >/dev/null 2>&1; then
      warnings+=("opencode CLI not found, skipping model availability check — model defaults from models.json were installed as-is")
    fi
    for agent in "${fresh_agents[@]}"; do
      model="$(models_json "$agent" model)"
      hint="$(models_json "$agent" family_hint)"
      variant="$(models_json "$agent" variant)"
      if [[ -z "$model" ]]; then
        warnings+=("no model configured in models.json for agent '$agent', agent left without injected model")
        continue
      fi
      # Step A: inject the default model (and variant, and family line, when
      # one is configured for this agent) — independent of opencode's presence.
      # The family is derived from the model id itself, so it stays correct
      # even if models.json's family_hint for the agent is ever absent.
      family="$(_family_for_model "$model")"
      if [[ -z "$family" ]]; then
        warnings+=("agent '$agent': model '$model' has no family_hint mapping in models.json — no '# Model family' line injected (family unknown)")
      fi
      if ! set_agent_model "$AGENT_DST_DIR/$agent.md" "$model" "$variant" "$family"; then
        warnings+=("could not write model into agent '$agent'")
        continue
      fi
      # Step B: availability check + replacement menu.
      if ! command -v opencode >/dev/null 2>&1; then
        continue
      fi
      provider="${model%%/*}"
      if ! list="$(opencode models "$provider" 2>/dev/null)"; then
        warnings+=("could not list models for provider '$provider' (agent '$agent') — model '$model' left as configured; see roster/MODELS.md for the role to preserve when picking a replacement")
        continue
      fi
      if grep -qxF "$model" <<<"$list"; then
        echo "  = agent '$agent': model available ($model)"
        continue
      fi
      candidates=()
      while IFS= read -r c; do
        [[ -n "$c" ]] && candidates+=("$c")
      done < <(grep -i -- "$hint" <<<"$list" 2>/dev/null)
      if [[ ${#candidates[@]} -eq 0 ]]; then
        warnings+=("model '$model' for agent '$agent' is not available and no '$hint' alternative found at provider '$provider' — left as configured, fix it manually; see roster/MODELS.md to pick a consistent replacement")
        continue
      fi
      if [[ ! -t 0 ]]; then
        warnings+=("agent '$agent': default model may not be available and no interactive TTY to choose a replacement — check roster/MODELS.md and adjust manually if needed")
        continue
      fi
      echo "Model '$model' configured for agent '$agent' is not available. Choose a replacement:"
      echo "(no reasoning-effort 'variant' is guessed for a replacement model — the variant injected from models.json is left as-is; double check it manually, a different model may use a different effort scale)"
      PS3="Enter choice: "
      select choice in "${candidates[@]}" "keep as configured (may fail at runtime)" "enter a different model manually"; do
        if [[ -z "$choice" ]]; then
          echo "Invalid choice." >&2
          continue
        fi
        case "$choice" in
          "keep as configured (may fail at runtime)")
            # Normalize: never let the menu label leak into the file — an
            # empty choice means "keep the injected models.json default".
            choice=""
            ;;
          "enter a different model manually")
            read -r -p "Model id: " manual
            if [[ -n "$manual" ]]; then choice="$manual"; else choice=""; fi
            ;;
        esac
        break
      done
      if [[ -n "$choice" ]]; then
        # The family line follows the model actually chosen, not the kit
        # default's: re-derive it from the replacement id (an unknown family
        # removes the line — a wrong lineage header is worse than none).
        family="$(_family_for_model "$choice")"
        if [[ -z "$family" ]]; then
          warnings+=("agent '$agent': replacement model '$choice' has no family_hint mapping in models.json — '# Model family' line removed (family unknown)")
        fi
        if set_agent_model "$AGENT_DST_DIR/$agent.md" "$choice" "" "$family"; then
          echo "  ~ agent '$agent': model replaced with '$choice'"
        else
          warnings+=("could not write chosen model into agent '$agent'")
        fi
      fi
    done
  fi
fi

# Shadowing check (global mode only): an inline `agent` entry in the config
# directory's opencode.json(c) masks the kit-managed files.
if [[ $GLOBAL_MODE -eq 1 ]]; then
  warn_shadowed_agents
fi
# Lock file: record the sync baseline for every kit-managed file whose target
# body matches the kit (freshly copied or still identical) — the reference
# point a future --update compares against. Soft-requires jq + shasum (the
# same tools --update hard-requires); without them, degrade with a warning:
# the next --update will simply bootstrap conservatively. Files preserved as
# local customizations get no entry (nothing was synced); the pre-commit hook
# gets hook/pre-commit only while it is identical to the kit hook.
if command -v jq >/dev/null 2>&1 && command -v shasum >/dev/null 2>&1; then
  if lock_init; then
    # Record the run's component selection, UNIONED into any existing array
    # (additive lock field — the schema version is unchanged). A selective
    # re-install must never shrink the recorded selection: a later plain
    # --update reads this array and only syncs these components.
    # --update --only=X uses the same union to add X without dropping others.
    lock_union_components "${ONLY_COMPONENTS[@]}"
    if [[ $HAS_WF -eq 1 || $HAS_ROSTER -eq 1 ]]; then
      shopt -s nullglob
      for src in "$AGENT_SRC_DIR"/*.md; do
        lock_record_if_synced "$src" "$AGENT_DST_DIR/$(basename "$src")" "agent/$(basename "$src")" 1
      done
      shopt -u nullglob
    fi
    lock_record_if_synced "$COMMAND_SRC_DIR/apprentice.md" "$COMMAND_DST_DIR/apprentice.md" "command/apprentice.md" 0
    if [[ $GLOBAL_MODE -eq 0 ]]; then
      if [[ $HAS_WF -eq 1 ]]; then
        lock_record_hook_if_synced
        lock_record_if_synced "$KIT_DIR/workflow/skill/dev-workflow/SKILL.md" "$TARGET/.opencode/skill/dev-workflow/SKILL.md" "skill/dev-workflow/SKILL.md" 0
        # CONVENTIONS.md and RULES.md: baseline the kit-managed prefix (the
        # `## Project rules` split) when the freshly copied (or still identical)
        # file matches the kit. CONVENTIONS.cpp.md, CONVENTIONS.cpp23.md
        # and CONVENTIONS.python.md are never copied by install, so they only
        # ever get a baseline from a later --update bootstrap.
        lock_record_rules_if_synced "CONVENTIONS.md"
        lock_record_rules_if_synced "RULES.md"
      fi
    fi
  fi
else
  warnings+=("jq or shasum unavailable — the lock file was not written; a future --update will bootstrap conservatively")
fi

# Usage component (global install, opt-in, §3.8): TTY question, default YES;
# --no-usage skips it. The choice is recorded in the lock (usage_enabled).
if [[ $GLOBAL_MODE -eq 1 && $UPDATE -eq 0 && $DOCTOR -eq 0 ]]; then
  _usage_on=1
  if [[ $NO_USAGE -eq 1 ]]; then
    _usage_on=0
  elif [[ -t 0 ]]; then
    read -r -p "Install the usage recorder + /dwk command (writes usage data under ~/.local/share/dev-workflow-kit/usage/)? [Y/n] " _ans
    [[ "$_ans" =~ ^[Nn] ]] && _usage_on=0
  fi
  if [[ $_usage_on -eq 1 ]]; then
    usage_install && usage_lock_flag true
  else
    usage_lock_flag false
    echo "usage recorder skipped (--no-usage or declined); re-run without it to install."
  fi
fi


echo ""
if [[ $GLOBAL_MODE -eq 1 ]]; then
  echo "=== dev-workflow-kit: global roster installed into $TARGET ==="
else
  echo "=== dev-workflow-kit: installed into $TARGET ==="
fi
echo "Components: ${ONLY_COMPONENTS[*]}"
if [[ -n "$KIT_VERSION" ]]; then
  echo "dev-workflow-kit $KIT_VERSION installed"
else
  echo "dev-workflow-kit installed (unknown version — VERSION file missing)"
fi
if [[ ${#copied[@]} -gt 0 ]]; then
  echo "Copied:"
  printf '  + %s\n' "${copied[@]}"
fi
if [[ ${#skipped[@]} -gt 0 ]]; then
  echo "Kept (not overwritten):"
  printf '  = %s\n' "${skipped[@]}"
fi
if [[ ${#warnings[@]} -gt 0 ]]; then
  echo "WARNING:"
  printf '  ! %s\n' "${warnings[@]}"
fi
if [[ $GLOBAL_MODE -eq 1 ]]; then
  echo "Done. Roster agents live in $TARGET/agent/ — if your opencode.json(c) still defines these agents inline, remove those entries (they shadow the kit-managed files; see README.md, Global roster)."
else
  echo "Done. Customize dev-workflow.json (e.g. test cmd) to enable the checks."
fi
