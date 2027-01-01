#!/usr/bin/env bash
set -euo pipefail
# Run the ordinary CI scheduler and test the sealed channel locally.
ROOT="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
export PLAN_FILE="${PLAN_FILE:-$ROOT/.build-output/affected-plan.json}"
python3 "$ROOT/scripts/channel-artifact.py" validate-plan --plan "$PLAN_FILE"
if [[ "$(jq '(.ordinary_recipes + .retest_recipes) | length' "$PLAN_FILE")" == 0 ]]; then
  echo 'No ordinary recipes selected.'
  exit 0
fi
bash "$ROOT/scripts/ordinary.sh" build
mapfile -t recipes < <(jq -r '.ordinary_recipes[], .retest_recipes[]' "$PLAN_FILE")
bash "$ROOT/scripts/ordinary.sh" test "${recipes[@]}"
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  printf 'Ordinary recipes built: %s\n' "$(jq -r '.ordinary_recipes | join(", ")' "$PLAN_FILE")" >>"$GITHUB_STEP_SUMMARY"
fi
