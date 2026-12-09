#!/usr/bin/env bash
# roster/build.sh — generate the roster artifacts derived from roster/models.json.
#
#   ./roster/build.sh           regenerate the committed artifacts in place
#   ./roster/build.sh --check   regenerate into a temp dir and compare with the
#                               committed files; exit 1 + a diff summary on drift
#
# Generated (committed, reviewable diffs):
#   roster/MODELS.md          two generated regions: the compact per-seat table
#                             (<!-- BEGIN GENERATED: roster -->) and the 4-tier
#                             grid (<!-- BEGIN GENERATED: tier-grid -->). The
#                             narratives outside both markers are hand-written
#                             and are never touched.
#   LEADERBOARD.html          the seat table between the markers
#                             <!-- BEGIN GENERATED: leaderboard-roster --> and
#                             <!-- END GENERATED: leaderboard-roster -->. Model
#                             ids and efforts come from models.json; stage,
#                             bench/date, score, cost and rationale come from
#                             roster/fragments/leaderboard-seats.json. The page
#                             header/footer outside the markers stay hand-written.
#   roster/injected-preview.md  per global agent: the model:/variant:/# Model
#                             family: lines init.sh injects at install time.
#   review rung prompts       the text between the markers
#                             <!-- BEGIN GENERATED: review-checklist --> and
#                             <!-- END GENERATED: review-checklist -->, spliced
#                             with roster/fragments/review-checklist.md. Listed
#                             in REVIEW_TARGETS below. The role-specific lines
#                             (escalation targets, intro, verdict) stay outside
#                             the markers and are hand-written.
#
# Single source: roster/models.json and roster/fragments/. Needs bash + jq
# (already required by init.sh). This script never writes outside the kit and
# never calls the network. init.sh --global refuses to deploy while --check fails.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC_JSON="$ROOT/roster/models.json"
GLOBAL_DIR="$ROOT/roster/global-agent"
MODELS_MD="$ROOT/roster/MODELS.md"
PREVIEW_MD="$ROOT/roster/injected-preview.md"
BEGIN_MARK='<!-- BEGIN GENERATED: roster -->'
END_MARK='<!-- END GENERATED: roster -->'
TIER_BEGIN='<!-- BEGIN GENERATED: tier-grid -->'
TIER_END='<!-- END GENERATED: tier-grid -->'
LEADERBOARD="$ROOT/LEADERBOARD.html"
LB_BEGIN='<!-- BEGIN GENERATED: leaderboard-roster -->'
LB_END='<!-- END GENERATED: leaderboard-roster -->'
FRAGMENT="$ROOT/roster/fragments/review-checklist.md"
LB_FRAGMENT="$ROOT/roster/fragments/leaderboard-seats.json"
REV_BEGIN='<!-- BEGIN GENERATED: review-checklist -->'
REV_END='<!-- END GENERATED: review-checklist -->'
# Review rung prompts that carry the spliced reviewer checklist (repo-relative).
REVIEW_TARGETS=(
  "roster/global-agent/cheap-review.md"
  "roster/global-agent/strong-review.md"
  "roster/global-agent/alt-review.md"
  "roster/global-agent/deep-review.md"
)

die() { echo "roster/build.sh: $*" >&2; exit 2; }

command -v jq >/dev/null 2>&1 || die "jq is required"
[[ -f "$SRC_JSON" ]] || die "missing $SRC_JSON"
jq -e 'type == "object"' "$SRC_JSON" >/dev/null 2>&1 || die "$SRC_JSON is not a JSON object"
[[ -f "$FRAGMENT" ]] || die "missing $FRAGMENT"
[[ -f "$LB_FRAGMENT" ]] || die "missing $LB_FRAGMENT"
jq -e 'type == "object" and has("project") and has("global") and has("order")' "$LB_FRAGMENT" >/dev/null 2>&1 || die "$LB_FRAGMENT is not a seat-data object"

# Exactly one BEGIN and one END marker in a target file: a missing or duplicated
# marker would make the awk splice drop or duplicate the rest of the file. Fail closed.
check_markers() {
  local file="$1" b e
  [[ -f "$file" ]] || die "missing $file"
  b="$(grep -cxF "$2" "$file" 2>/dev/null || true)"
  e="$(grep -cxF "$3" "$file" 2>/dev/null || true)"
  [[ "$b" == 1 && "$e" == 1 ]] || die "$file must contain exactly one BEGIN and one END marker (found BEGIN=$b END=$e)"
}
check_markers "$MODELS_MD" "$BEGIN_MARK" "$END_MARK"
check_markers "$MODELS_MD" "$TIER_BEGIN" "$TIER_END"
check_markers "$LEADERBOARD" "$LB_BEGIN" "$LB_END"
for t in "${REVIEW_TARGETS[@]}"; do check_markers "$ROOT/$t" "$REV_BEGIN" "$REV_END"; done

# The roster names: every *.md in roster/global-agent (the files that install).
# An agent with no models.json entry is rendered as "(no model entry)" — the
# install then warns and skips the injection, so the gap is visible, not fatal.
agent_names() {
  local f
  for f in "$GLOBAL_DIR"/*.md; do
    [[ -e "$f" ]] || continue
    basename "$f" .md
  done
}

# Fields of one global agent entry: model, variant, family_hint (may be "").
entry_field() {
  jq -r --arg a "$1" --arg f "$2" '.global[$a][$f] // ""' "$SRC_JSON"
}

# Project seats (top-level keys except the roster and the neutral maps).
project_seats() {
  jq -r 'to_entries[]
    | select(.key != "global" and .key != "prices" and .key != "renamed" and .key != "retired")
    | .key' "$SRC_JSON"
}

# MODELS.md generated block (between the markers, markers excluded).
render_models_block() {
  local name model variant fam seat
  echo "The block below is generated from \`roster/models.json\` by \`roster/build.sh\` — do not edit it by hand."
  echo
  echo "**Project seats** (\`.opencode/agent/\`, \`init.sh\` project mode):"
  echo
  echo "| Seat | Model | Variant | Family |"
  echo "|---|---|---|---|"
  while IFS= read -r seat; do
    model="$(jq -r --arg a "$seat" '.[$a].model // ""' "$SRC_JSON")"
    variant="$(jq -r --arg a "$seat" '.[$a].variant // "—"' "$SRC_JSON")"
    fam="$(jq -r --arg a "$seat" '.[$a].family_hint // "—"' "$SRC_JSON")"
    echo "| \`$seat\` | \`$model\` | $variant | $fam |"
  done < <(project_seats)
  echo
  echo "**Global roster** (\`roster/global-agent/*.md\`, \`init.sh --global\`):"
  echo
  echo "| Agent | Model | Variant | Family |"
  echo "|---|---|---|---|"
  while IFS= read -r name; do
    model="$(entry_field "$name" model)"
    variant="$(entry_field "$name" variant)"
    fam="$(entry_field "$name" family_hint)"
    if [[ -z "$model" ]]; then
      echo "| \`$name\` | *(no model entry)* | — | — |"
    else
      echo "| \`$name\` | \`$model\` | ${variant:-—} | ${fam:-—} |"
    fi
  done < <(agent_names)
}

# MODELS.md 4-tier grid: rows = function, columns = tier. Both come from the
# per-seat fields in models.json; the score/cost suffix comes from the
# leaderboard fragment (which stays bench-data-only — no duplicated tier).
# A vacant seat has no file and no model; it renders as a STOP cell. Unknown
# tier/function values fail closed rather than silently dropping a rung.
# "special" is the arbiter's non-tier column: a seat outside the four tiers
# (OD-5), not a fifth rung tier.
TIER_COLUMNS=(cheap strong alt deep special)
# Includes seats added by the later rename switch; empty functions emit no row.
FUNCTION_ORDER=(design design-review code mech review explore advisor arbiter)

render_tier_grid() {
  local name tier fn model variant desc nxt vacant score cost display cell
  local idx i fi=-1 ti=-1
  local -a cells=() seen=()
  # Unit separator is a non-whitespace IFS character: an empty variant field
  # must stay empty, or every following field shifts one column to the left.
  while IFS=$'\x1f' read -r name tier fn model variant desc nxt vacant; do
    [[ -n "$name" ]] || continue
    fi=-1; ti=-1
    for i in "${!FUNCTION_ORDER[@]}"; do
      [[ "${FUNCTION_ORDER[$i]}" == "$fn" ]] && fi=$i
    done
    for i in "${!TIER_COLUMNS[@]}"; do
      [[ "${TIER_COLUMNS[$i]}" == "$tier" ]] && ti=$i
    done
    [[ $fi -ge 0 && $ti -ge 0 ]] \
      || die "models.json: unknown tier '$tier' or function '$fn' on '$name'"
    idx=$((fi * ${#TIER_COLUMNS[@]} + ti))
    score="$(lb_field global "$name" score)"
    cost="$(lb_field global "$name" cost)"
    if [[ "$vacant" == "true" ]]; then
      cell="**vacant → STOP** — $desc (next: \`$nxt\`)"
    else
      display="$model"
      display="${display#fireworks-ai/accounts/fireworks/models/}"
      display="${display#github-copilot/}"
      display="${display#ai-gateway-misc/}"
      cell="\`$name\` **$display**"
      [[ -n "$variant" ]] && cell="$cell \`$variant\`"
      [[ -n "$score" ]] && cell="$cell — $score"
      [[ -n "$cost" ]] && cell="$cell @ $cost"
      cell="$cell — $desc"
      if [[ "$nxt" == "stop" ]]; then
        cell="$cell (next: stop)"
      else
        cell="$cell (next → \`$nxt\`)"
      fi
    fi
    if [[ -n "${cells[$idx]:-}" ]]; then
      cells[$idx]="${cells[$idx]}<br>$cell"
    else
      cells[$idx]="$cell"
    fi
    seen[$fi]=1
  done < <(jq -r '.global | to_entries[]
      | select(.value.tier != null and .value.function != null)
      | [.key, .value.tier, .value.function, (.value.model // ""),
         (.value.variant // ""), (.value.description // ""),
         (.value.next // ""), (.value.vacant // false | tostring)]
      | join("\u001f")' "$SRC_JSON")
  echo "The grid below is generated from \`tier\`/\`function\`/\`description\`/\`next\` in \`roster/models.json\`; scores and costs come from \`roster/fragments/leaderboard-seats.json\`. Do not edit it by hand."
  echo
  echo '| Function \ tier | cheap | strong | alt | deep | special (no ladder) |'
  echo '|---|---|---|---|---|---|'
  local fn label row
  for fi in "${!FUNCTION_ORDER[@]}"; do
    [[ "${seen[$fi]:-0}" == 1 ]] || continue
    row=""
    for ti in "${!TIER_COLUMNS[@]}"; do
      idx=$((fi * ${#TIER_COLUMNS[@]} + ti))
      row="$row| ${cells[$idx]:-—} "
    done
    fn="${FUNCTION_ORDER[$fi]}"
    case "$fn" in
      code) label="code (impl)" ;;
      review) label="code-review" ;;
      *) label="$fn" ;;
    esac
    echo "| $label $row|"
  done
}

# LEADERBOARD.html seat table: model id + effort derive from models.json; every
# other cell is data in roster/fragments/leaderboard-seats.json, keyed by scope.
# The fragment's "order" is the global row order of the committed HTML page.
lb_field() {
  jq -r --arg s "$1" --arg a "$2" --arg f "$3" '.[$s][$a][$f] // ""' "$LB_FRAGMENT"
}

check_lb_seats() {
  local seat inst name found=0
  local -a ordered=() installed=()
  while IFS= read -r seat; do
    jq -e --arg a "$seat" '.project[$a] | type == "object"' "$LB_FRAGMENT" >/dev/null 2>&1 \
      || die "leaderboard-seats.json: missing project entry for '$seat'"
  done < <(project_seats)
  while IFS= read -r name; do installed+=("$name"); done < <(agent_names)
  for name in "${installed[@]}"; do
    jq -e --arg a "$name" '.global[$a] | type == "object"' "$LB_FRAGMENT" >/dev/null 2>&1 \
      || die "leaderboard-seats.json: missing global entry for '$name'"
  done
  while IFS= read -r name; do ordered+=("$name"); done < <(jq -r '.order[]' "$LB_FRAGMENT")
  [[ ${#ordered[@]} -eq ${#installed[@]} ]] \
    || die "leaderboard-seats.json: order has ${#ordered[@]} seats, models.json ships ${#installed[@]} global agents"
  for inst in "${installed[@]}"; do
    found=0
    for name in "${ordered[@]}"; do [[ "$name" == "$inst" ]] && found=1; done
    [[ $found -eq 1 ]] || die "leaderboard-seats.json: order omits global agent '$inst'"
  done
}

leaderboard_row() {
  local scope="$1" seat="$2" model variant display stage label decided score cost why
  model="$(jq -r --arg s "$scope" --arg a "$seat" \
    'if $s == "project" then .[$a] else .global[$a] end | .model // ""' "$SRC_JSON")"
  variant="$(jq -r --arg s "$scope" --arg a "$seat" \
    'if $s == "project" then .[$a] else .global[$a] end | .variant // "default"' "$SRC_JSON")"
  display="$model"
  display="${display#fireworks-ai/accounts/fireworks/models/}"
  display="${display#github-copilot/}"
  display="${display#ai-gateway-misc/}"
  stage="$(lb_field "$scope" "$seat" stage)"
  label="$(lb_field "$scope" "$seat" label)"
  decided="$(lb_field "$scope" "$seat" decided_on)"
  score="$(lb_field "$scope" "$seat" score)"
  cost="$(lb_field "$scope" "$seat" cost)"
  why="$(lb_field "$scope" "$seat" why)"
  printf '<tr><td class="stage">%s</td><td><code>%s</code> %s</td><td>%s <code>%s</code></td><td>%s</td><td class="num">%s</td><td class="num">%s</td><td class="why">%s</td></tr>\n' \
    "$stage" "$seat" "$label" "$display" "$variant" "$decided" "$score" "$cost" "$why"
}

render_leaderboard_table() {
  local seat
  check_lb_seats
  echo '<table>'
  echo '<caption>Current seats — stage / rung / model &middot; effort / decision bench &middot; date / score / cost / rationale and fallback</caption>'
  echo '<thead>'
  echo '<tr><th>Stage</th><th>Seat (rung)</th><th>Model &middot; effort</th><th>Decided on</th><th class="num">Score</th><th class="num">$/task</th><th class="why">Why this seat — and fallback if it regresses</th></tr>'
  echo '</thead>'
  echo '<tbody>'
  while IFS= read -r seat; do leaderboard_row project "$seat"; done < <(project_seats)
  while IFS= read -r seat; do leaderboard_row global "$seat"; done < <(jq -r '.order[]' "$LB_FRAGMENT")
  echo '</tbody>'
  echo '</table>'
}

# roster/injected-preview.md : the injected lines as installed, per agent.
render_preview() {
  local name model variant fam
  echo "# Injected block preview (generated)"
  echo
  echo "Generated by \`roster/build.sh\` from \`roster/models.json\` (\`global\` section)."
  echo "These are the frontmatter lines \`init.sh --global\` injects into each installed"
  echo "agent (see \`set_agent_model\` in \`init.sh\`). Do not edit; regenerate."
  echo
  while IFS= read -r name; do
    echo "## $name"
    echo
    echo '```yaml'
    model="$(entry_field "$name" model)"
    if [[ -z "$model" ]]; then
      echo "# (no model entry in models.json — install warns and injects nothing)"
    else
      variant="$(entry_field "$name" variant)"
      fam="$(entry_field "$name" family_hint)"
      echo "model: $model"
      [[ -n "$variant" ]] && echo "variant: $variant"
      [[ -n "$fam" ]] && echo "# Model family: $fam."
    fi
    echo '```'
    echo
  done < <(agent_names)
}

# splice SRC BEGIN END BLOCK_FILE OUT : copy SRC to OUT with the text between
# the markers replaced by the content of BLOCK_FILE (markers kept).
splice() {
  awk -v b="$2" -v e="$3" -v blk="$4" '
    $0 == b { print; while ((getline line < blk) > 0) print line; close(blk); skip = 1; next }
    $0 == e { skip = 0 }
    !skip { print }
  ' "$1" > "$5"
}

# generate OUT_DIR : write every generated artifact into OUT_DIR under the names
# listed by artifact_pairs (MODELS.md and LEADERBOARD.html are rebuilt from the
# committed copies, replacing only the region between their markers).
generate() {
  local out="$1" block lb_block grid i=0 t
  block="$(mktemp)"
  lb_block="$(mktemp)"
  grid="$(mktemp)"
  render_models_block > "$block"
  render_leaderboard_table > "$lb_block"
  render_tier_grid > "$grid"
  cp "$grid" "$out/tier-grid.md"
  splice "$MODELS_MD" "$BEGIN_MARK" "$END_MARK" "$block" "$out/MODELS-staged.md"
  splice "$out/MODELS-staged.md" "$TIER_BEGIN" "$TIER_END" "$grid" "$out/MODELS.md"
  splice "$LEADERBOARD" "$LB_BEGIN" "$LB_END" "$lb_block" "$out/LEADERBOARD.html"
  rm -f "$block" "$lb_block" "$grid"
  render_preview > "$out/injected-preview.md"
  for t in "${REVIEW_TARGETS[@]}"; do
    splice "$ROOT/$t" "$REV_BEGIN" "$REV_END" "$FRAGMENT" "$out/review-$i.md"
    i=$((i + 1))
  done
}

# artifact_pairs : one "generated-name:committed-path" line per artifact.
artifact_pairs() {
  local i=0 t
  echo "MODELS.md:$MODELS_MD"
  echo "LEADERBOARD.html:$LEADERBOARD"
  echo "injected-preview.md:$PREVIEW_MD"
  for t in "${REVIEW_TARGETS[@]}"; do
    echo "review-$i.md:$ROOT/$t"
    i=$((i + 1))
  done
}

if [[ "${1:-}" == "--check" ]]; then
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  generate "$tmp"
  drift=0
  while IFS= read -r pair; do
    gen="$tmp/${pair%%:*}"; committed="${pair#*:}"
    if [[ ! -f "$committed" ]]; then
      echo "drift: ${committed#$ROOT/} is missing (run roster/build.sh)" >&2
      drift=1
    elif ! cmp -s "$gen" "$committed"; then
      summary="$(diff "$committed" "$gen" | awk '/^</{d++} /^>/{a++} END{printf "+%d/-%d lines", a+0, d+0}')" || true
      echo "drift: ${committed#$ROOT/} differs from models.json ($summary)" >&2
      diff -u "$committed" "$gen" | head -40 >&2 || true
      drift=1
    fi
  done < <(artifact_pairs)
  # The 4-tier grid lives inside MODELS.md, so the whole-file pair above already
  # catches it; this targeted comparison names the region in the drift report.
  awk -v b="$TIER_BEGIN" -v e="$TIER_END" \
    '$0 == b { inside=1; next } $0 == e { inside=0 } inside' \
    "$MODELS_MD" > "$tmp/tier-grid-committed.md"
  if ! cmp -s "$tmp/tier-grid.md" "$tmp/tier-grid-committed.md"; then
    echo "drift: roster/MODELS.md tier-grid differs from the models.json fields (run roster/build.sh)" >&2
    diff -u "$tmp/tier-grid-committed.md" "$tmp/tier-grid.md" | head -40 >&2 || true
    drift=1
  fi
  if [[ $drift -ne 0 ]]; then
    echo "roster/build.sh --check: FAILED — run roster/build.sh and commit the result." >&2
    exit 1
  fi
  echo "roster/build.sh --check: OK — generated roster artifacts match models.json"
  exit 0
fi

[[ $# -eq 0 ]] || die "unknown argument: $1 (usage: build.sh [--check])"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
generate "$tmp"
cp "$tmp/MODELS.md" "$MODELS_MD"
cp "$tmp/LEADERBOARD.html" "$LEADERBOARD"
cp "$tmp/injected-preview.md" "$PREVIEW_MD"
i=0
for t in "${REVIEW_TARGETS[@]}"; do
  cp "$tmp/review-$i.md" "$ROOT/$t"
  i=$((i + 1))
done
echo "roster/build.sh: wrote ${MODELS_MD#$ROOT/}, ${LEADERBOARD#$ROOT/}, ${PREVIEW_MD#$ROOT/} and ${#REVIEW_TARGETS[@]} review prompt(s)"
