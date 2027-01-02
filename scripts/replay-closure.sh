#!/usr/bin/env bash
set -euo pipefail

root="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
work="$root/.build-output/stage-work/closure"
published="${DEVKIT_CHANNEL:-https://prefix.dev/black-desk}"
plan="${PLAN_FILE:-$root/.build-output/affected-plan.json}"

# Keep one copy of the published fallback for all three rounds. Only the
# working closure channel changes as recipes are taken or built.
snapshot="$(mktemp -d "${TMPDIR:-/tmp}/devkit-published-XXXXXXXX")"
trap 'chmod -R u+w "$snapshot"; rm -rf -- "$snapshot"' EXIT
python3 "$root/scripts/channel-snapshot.py" --channel "$published" --output "$snapshot/channel"
local_channel="$(python3 -c 'from pathlib import Path; import sys; print(Path(sys.argv[1]).as_uri())' "$snapshot/channel")"
python3 "$root/scripts/channel-generation.py" "$local_channel" --plan "$plan"
expected_index="$(jq -r '.published_index_sha256 // empty' "$plan")"
if [[ -n "$expected_index" ]]; then
  index="$(python3 "$root/scripts/channel-generation.py" "$local_channel" --index-digest)"
  if [[ "$index" != "$expected_index" ]]; then
    echo 'Published index differs from Plan. Re-run the entire Packages workflow from Plan.' >&2
    exit 1
  fi
fi
chmod -R a-w "$snapshot/channel"
export DEVKIT_CHANNEL="$local_channel"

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
