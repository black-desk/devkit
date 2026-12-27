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
  bash "$ROOT/scripts/bootstrap.sh" dirty
  bash "$ROOT/scripts/bootstrap.sh" result
  bash "$ROOT/scripts/bootstrap.sh" selfhost
  bash "$ROOT/scripts/bootstrap.sh" test
  inputs+=(--input selfhost "$ROOT/channels/result-rebuild")
fi
if [[ "$(jq '.ordinary_recipes + .retest_recipes | length' "$PLAN_FILE")" != 0 ]]; then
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
