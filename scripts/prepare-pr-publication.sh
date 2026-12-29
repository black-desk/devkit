#!/usr/bin/env bash
set -euo pipefail

# Stage a verified PR candidate for the existing Publish job. All downloads and
# checks happen in scratch space so that the normal plan can run on a miss.
run="$1" pr_head="$2" output="$(realpath -m "$3")"
root="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
mkdir -p "$(dirname "$output")"
scratch="$(mktemp -d "$(dirname "$output")/pr-candidate.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
publication="$scratch/publication"
mkdir "$publication"

gh run download "$run" --name build-plan --dir "$scratch/plan"
plan="$scratch/plan/affected-plan.json"
tested_head="$(jq -er '.head_sha | select(test("^[0-9a-f]{40}$"))' "$plan")"
index="$(jq -er '.published_index_sha256 | select(test("^[0-9a-f]{64}$"))' "$plan")"
tree="$(git rev-parse 'HEAD^{tree}')"
tested_commit="$(gh api "repos/$GITHUB_REPOSITORY/git/commits/$tested_head")"
if ! jq -e --arg tree "$tree" --arg head "$pr_head" \
  '.tree.sha == $tree and (.sha == $head or any(.parents[]; .sha == $head))' \
  <<<"$tested_commit" >/dev/null; then
  echo 'The tested PR checkout does not match the merged tree.' >&2
  exit 1
fi

check_baseline() {
  python3 scripts/channel-generation.py "$DEVKIT_CHANNEL" --plan "$plan"
  if [[ "$(python3 scripts/channel-generation.py "$DEVKIT_CHANNEL" --index-digest)" != "$index" ]]; then
    echo 'The published channel index differs from the one used by the PR.' >&2
    return 1
  fi
}
check_baseline

gh run download "$run" --name verification-inputs --dir "$scratch/verification"
table="$scratch/verification/fingerprints.json"
graph=scripts/dependency-graph/graph
bash "$graph" fingerprints validate-manifest --channel "$DEVKIT_CHANNEL" --table "$table"

inputs=() sidecars=()
for stage in closure ordinary; do
  if [[ "$stage" == closure ]]; then
    [[ "$(jq -r '.bootstrap_required' "$plan")" == true ]] || continue
  else
    [[ "$(jq '.ordinary_recipes | length' "$plan")" != 0 ]] || continue
  fi
  gh run download "$run" --name "$stage-channel" --dir "$scratch"
  python3 -m tarfile --filter data --extract "$scratch/$stage-channel.tar.gz" "$scratch"
  inputs+=(--input "$stage" "$scratch/$stage")
  sidecars+=("$scratch/$stage")
done

DEVKIT_FINGERPRINTS="$table" python3 scripts/channel-artifact.py merge \
  --plan "$plan" --tested-head "$tested_head" --channel "$publication/result" "${inputs[@]}"
python3 scripts/published-manifest.py --channel "$publication/result" \
  --output "$scratch/published.json"
bash "$graph" fingerprints table-merge --previous "$table" --sidecars "${sidecars[@]}" \
  --uploaded "$scratch/published.json" --output "$publication/merged-fingerprints.json"
check_baseline

if [[ "$(jq '.packages | length' "$scratch/published.json")" == 0 ]] &&
  jq -e --slurpfile merged "$publication/merged-fingerprints.json" \
    '(.packages | sort_by(.subdir, .filename)) == ($merged[0].packages | sort_by(.subdir, .filename))' \
    "$table" >/dev/null; then
  echo 'result=unchanged' >>"$GITHUB_OUTPUT"
  echo "PR run $run verified the channel. No packages or fingerprints changed." >>"$GITHUB_STEP_SUMMARY"
  exit 0
fi

cp "$plan" "$publication/affected-plan.json"
cp "$table" "$publication/fingerprints.json"
mv "$publication" "$output"
echo 'result=publish' >>"$GITHUB_OUTPUT"
echo "Publishing verified packages from PR run $run." >>"$GITHUB_STEP_SUMMARY"
