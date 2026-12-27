#!/usr/bin/env bash
set -euo pipefail
# Local convenience entry point; CI runs these same steps in separate jobs.
ROOT="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
export PLAN_FILE="${PLAN_FILE:-$ROOT/.build-output/affected-plan.json}"
bash "$ROOT/scripts/affected-plan.sh" "$@"
if [[ "$(jq '.selected | length' "$PLAN_FILE")" != 0 && -z "${DEVKIT_FINGERPRINTS:-}" ]]; then
  export DEVKIT_FINGERPRINTS="$ROOT/.build-output/level-inputs/fingerprints.json"
  graph="$ROOT/scripts/dependency-graph/graph"
  channel="${DEVKIT_CHANNEL:-https://prefix.dev/black-desk}"
  if bash "$graph" fingerprints fetch-manifest --channel "$channel" --output "$DEVKIT_FINGERPRINTS"; then
    :
  else
    status=$?
    [[ "$status" == 3 ]] || exit "$status"
    bash "$graph" fingerprints table-init --channel "$channel" --output "$DEVKIT_FINGERPRINTS"
  fi
fi
inputs=()
if [[ "$(jq -r '.bootstrap_required' "$PLAN_FILE")" == true ]]; then
  # Build two rounds and verify the second round in the third.
  converged=false
  for ((round = 1; round <= 3; round++)); do
    args=()
    ((round > 1)) && args=(--resume)
    set +e
    bash "$ROOT/scripts/closure.sh" "${args[@]}"
    code=$?
    set -e
    ((code == 0)) && {
      converged=true
      break
    }
    ((code == 75)) || exit "$code"
  done
  [[ "$converged" == true ]] || {
    echo 'error: the closure did not finish verification in three rounds' >&2
    exit 1
  }
  bash "$ROOT/scripts/closure.sh" test
  inputs+=(--input closure "$ROOT/channels/closure")
fi
if [[ "$(jq '(.ordinary_recipes + .retest_recipes) | length' "$PLAN_FILE")" != 0 ]]; then
  bash "$ROOT/scripts/build-ordinary.sh"
  if [[ "$(jq '.ordinary_recipes | length' "$PLAN_FILE")" != 0 ]]; then
    inputs+=(--input ordinary "$ROOT/channels/ordinary")
  fi
fi
if ((${#inputs[@]})); then
  python3 "$ROOT/scripts/channel-artifact.py" merge --plan "$PLAN_FILE" \
    --channel "$ROOT/channels/result" "${inputs[@]}"
else
  rm -rf -- "$ROOT/channels/result"
  mkdir -p "$ROOT/channels/result"
fi
