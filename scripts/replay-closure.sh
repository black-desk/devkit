#!/usr/bin/env bash
set -euo pipefail

root="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
work="$root/.build-output/stage-work/closure"
args=()
for round in 1 2 3; do
  if bash "$root/scripts/closure.sh" "${args[@]}" --deadline "$DEVKIT_DEADLINE"; then
    exit 0
  else
    status=$?
    [[ "$status" == 75 ]] || exit "$status"
  fi
  # A fresh slot replays from round one using package caches. Within a slot
  # keep the round-two signatures on disk until round three.
  [[ "$(jq -r .round "$work/state.json")" != "$round" ]] || exit 75
  args=(--resume)
done
exit 75
