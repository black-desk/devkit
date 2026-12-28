#!/usr/bin/env bash
set -euo pipefail

# Produce the single revision-checked plan consumed by local and CI stages.

ROOT="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
DEVKIT_CHANNEL="${DEVKIT_CHANNEL:-https://prefix.dev/black-desk}"
PLAN_FILE="${PLAN_FILE:-$ROOT/.build-output/affected-plan.json}"
HEAD_SHA="$(git -C "$ROOT" rev-parse HEAD)"

append_summary() {
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    printf '%s\n' "$1" >>"$GITHUB_STEP_SUMMARY"
  fi
}

BASE_SHA=''
if (($# == 2)) && [[ "$1" == --published-table ]]; then
  plan_baseline=(--published-table "$(realpath "$2")" --channel "$DEVKIT_CHANNEL")
elif (($# == 1)); then
  BASE_SHA="$1"
  git -C "$ROOT" cat-file -e "$BASE_SHA^{commit}" || {
    printf 'error: base commit not found: %s\n' "$BASE_SHA" >&2
    exit 1
  }
  plan_baseline=("$BASE_SHA")
else
  printf 'usage: %s BASE_SHA | --published-table PATH\n' "$0" >&2
  exit 2
fi

for tool in git jq curl rattler-build rattler-index; do
  command -v "$tool" >/dev/null 2>&1 || {
    printf 'error: required tool not found: %s\n' "$tool" >&2
    exit 1
  }
done

verify_standalone_target_channel() {
  local subdir relation

  for subdir in linux-64 noarch; do
    relation="$(
      curl -fsSL "$DEVKIT_CHANNEL/$subdir/repodata.json" |
        jq -r '.info.channel_relations // {} | (.base // "") + "|" + (.overrides // "")'
    )"
    [[ "$relation" == "|" ]] || {
      printf 'error: %s/%s declares a CEP 42 channel relation: %s\n' \
        "$DEVKIT_CHANNEL" "$subdir" "$relation" >&2
      printf 'Clear the base and override channel relations in the prefix.dev settings.\n' >&2
      return 1
    }
  done
}

mkdir -p "$(dirname "$PLAN_FILE")"
# Validate revisions and order recipes before solving individual builds.
bash "$ROOT/scripts/dependency-graph/graph" plan --root "$ROOT" \
  --check --json "${plan_baseline[@]}" >"$PLAN_FILE"

jq --arg head "$HEAD_SHA" --arg base "$BASE_SHA" '
  # The empty-selection report of the planner has no scheduling fields.
  . + {
    ordinary_levels: (.ordinary_levels // []),
    # A report from before the classification exists publishes all it selects.
    retest_recipes: (.retest_recipes // []),
    ordinary_recipes: (
      .ordinary_recipes //
      [.selected[] | select(.bootstrap == false) | .recipe | sub("^recipes/"; "")] | reduce .[] as $recipe
      ([]; if index($recipe) == null then . + [$recipe] else . end)
    )
  } + {
    head_sha: $head,
    base_sha: (if $base == "" then null else $base end),
    bootstrap_required: any(.selected[]; .bootstrap),
    # The closure is iterated against the published channel in the pull
    # request path; the old staged bootstrap is gone.
    closure_iteration: true
  }
' "$PLAN_FILE" >"$PLAN_FILE.tmp"
mv "$PLAN_FILE.tmp" "$PLAN_FILE"
python3 "$ROOT/scripts/channel-artifact.py" validate-plan --plan "$PLAN_FILE"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  {
    printf 'bootstrap_required=%s\n' "$(jq -r '.bootstrap_required' "$PLAN_FILE")"
    printf 'ordinary_required=%s\n' "$(jq -r '(.ordinary_recipes + .retest_recipes) | length > 0' "$PLAN_FILE")"
    printf 'build_required=%s\n' "$(jq -r '.selected | length > 0' "$PLAN_FILE")"
    # Compact JSON, one line per job output; the workflow reads them with fromJson.
    printf 'ordinary_levels=%s\n' "$(jq -c '.ordinary_levels' "$PLAN_FILE")"
    printf 'ordinary_level_count=%s\n' "$(jq '.ordinary_levels | length' "$PLAN_FILE")"
    printf 'ordinary_last_artifact=%s\n' "$(jq -r '
      .ordinary_levels | length | if . > 0 then "ordinary-level-\(. - 1)" else "" end
    ' "$PLAN_FILE")"
    printf 'ordinary_recipes=%s\n' "$(jq -c '.ordinary_recipes' "$PLAN_FILE")"
    printf 'retest_recipes=%s\n' "$(jq -c '.retest_recipes' "$PLAN_FILE")"
    printf 'test_recipes=%s\n' "$(jq -c '(.ordinary_recipes + .retest_recipes) | unique' "$PLAN_FILE")"
  } >>"$GITHUB_OUTPUT"
fi
if [[ "$(jq '.selected | length' "$PLAN_FILE")" == 0 ]]; then
  append_summary 'No recipe changes; package build skipped.'
  exit 0
fi
verify_standalone_target_channel

FULL_REBUILD="$(jq '.global_change | if . then 1 else 0 end' "$PLAN_FILE")"
mapfile -t CHANGED_RECIPES < <(jq -r '.changed_recipes[]' "$PLAN_FILE")

printf 'Affected package plan:\n'
jq . "$PLAN_FILE"

append_summary '## Affected package builds'
append_summary ''
if [[ -n "$BASE_SHA" ]]; then
  append_summary "- Base: \`${BASE_SHA}\`"
else
  append_summary "- Base: published channel \`${DEVKIT_CHANNEL}\`"
fi
append_summary "- Head: \`${HEAD_SHA}\`"
append_summary '- Target channel relations: none'
append_summary "- Global bootstrap input change: $(
  if ((FULL_REBUILD)); then
    printf 'yes'
  else
    printf 'no'
  fi
)"
append_summary ''
if [[ -n "$BASE_SHA" ]]; then
  append_summary '### Changed recipe roots'
  append_summary ''
  for recipe in "${CHANGED_RECIPES[@]}"; do
    append_summary "- \`${recipe}\`"
  done
fi

append_summary ''
append_summary '### Rebuild plan'
append_summary ''
append_summary '| Package | Recipe | Layer | Reason |'
append_summary '| ------- | ------ | ----- | ------ |'

while IFS=$'\t' read -r package recipe bootstrap reasons; do
  layer=ordinary
  ((bootstrap == 1)) && layer=bootstrap
  append_summary "| \`${package}\` | \`${recipe#recipes/}\` | ${layer} | ${reasons} |"
done < <(
  jq -r '.selected[] | [
    .package,
    .recipe,
    (.bootstrap | if . then 1 else 0 end),
    (.reasons | join("; "))
  ] | @tsv' "$PLAN_FILE"
)

append_summary ''
