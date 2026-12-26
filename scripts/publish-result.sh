#!/usr/bin/env bash
set -euo pipefail

ROOT="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
PREFIX_CHANNEL="${PREFIX_CHANNEL:-black-desk}"

append_summary() {
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    printf '%s\n' "$1" >>"$GITHUB_STEP_SUMMARY"
  fi
}

command -v rattler-build >/dev/null 2>&1 || {
  printf 'error: required tool not found: rattler-build\n' >&2
  exit 1
}

archives=()
for subdir in linux-64 noarch; do
  while IFS= read -r -d '' archive; do
    archives+=("$archive")
  done < <(
    find "$ROOT/channels/result/$subdir" -maxdepth 1 -type f \
      \( -name '*.conda' -o -name '*.tar.bz2' \) -print0 2>/dev/null
  )
done

# Record the published set for the channel cleanup job. The manifest comes
# from the indexed repodata, so package names are never parsed from filenames.
python3 "$ROOT/scripts/published-manifest.py" \
  --channel "$ROOT/channels/result" \
  --output "$ROOT/.build-output/published-manifest.json"

# The planner checks a build number against Git; the channel may hold a higher
# build of the same version from a branch that was published in the meantime.
bash "$ROOT/scripts/dependency-graph/graph" fingerprints check-numbers \
  --channel "https://prefix.dev/$PREFIX_CHANNEL" \
  --manifest "$ROOT/.build-output/published-manifest.json"

if ((${#archives[@]} == 0)); then
  printf 'No package archives in channels/result; upload skipped.\n'
  exit 0
fi

# An archive whose identity is already published with the same payload is
# left out; one with another payload is a conflict, since the channel would
# keep a build that differs from the one this tree verified. The table is the
# one the publish job collected or derived from the channel.
graph="$ROOT/scripts/dependency-graph/graph"
upload_plan="$ROOT/.build-output/upload-plan.txt"
bash "$graph" fingerprints upload-plan \
  --tables "${DEVKIT_FINGERPRINTS:-$ROOT/.build-output/level-inputs/fingerprints.json}" \
  --output "$upload_plan" "${archives[@]}"
mapfile -t archives < <(sed '/^$/d' "$upload_plan")
if ((${#archives[@]} == 0)); then
  printf 'Every archive is already published with the same payload; upload skipped.\n'
  exit 0
fi

printf 'Uploading %d package archive(s) to prefix.dev/%s:\n' \
  "${#archives[@]}" "$PREFIX_CHANNEL"
for archive in "${archives[@]}"; do
  printf '  - %s\n' "${archive#"$ROOT"/}"
done

append_summary '## Published packages'
append_summary ''
append_summary "- Channel: \`${PREFIX_CHANNEL}\`"
append_summary "- Uploaded archives: ${#archives[@]}"
append_summary ''
append_summary '| Archive | Platform |'
append_summary '| ------- | -------- |'

for archive in "${archives[@]}"; do
  case "$archive" in
    */linux-64/*) platform='linux-64' ;;
    */noarch/*) platform='noarch' ;;
    *) platform='unknown' ;;
  esac
  append_summary "| \`${archive##*/}\` | \`${platform}\` |"
done

rattler-build upload prefix \
  --channel "$PREFIX_CHANNEL" \
  "${archives[@]}"
