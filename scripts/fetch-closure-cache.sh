#!/usr/bin/env bash
set -euo pipefail
shopt -s nullglob

run_id="$1"
cache="$(realpath -m "$2")"
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT

# The caller supplies the available artifact names, newest run first. Keep the
# sealed channel and every checkpoint of that run. A newer run that stops
# early can contribute its checkpoints before we reach an older sealed channel.
sealed=false
while read -r _ artifact; do
  rm -rf -- "$scratch"/*
  if ! gh run download "$run_id" --name "$artifact" --dir "$scratch" </dev/null; then
    continue
  fi
  if ! tar --extract --gzip --file "$scratch/$artifact.tar.gz" --directory "$scratch"; then
    continue
  fi
  channel=channel
  if [[ "$artifact" == closure-channel ]]; then
    channel=closure
  fi
  imported=0
  for archive in "$scratch/$channel"/{linux-64,noarch}/*.{conda,tar.bz2}; do
    sidecar="$archive.fingerprint.json"
    [[ -f "$archive" && -f "$sidecar" ]] || continue
    fingerprint="$(jq -r '.fingerprint | strings | select(test("^[0-9a-f]{64}$"))' "$sidecar")"
    [[ -n "$fingerprint" ]] || continue
    relative="${archive#"$scratch/$channel/"}"
    target="$cache/$fingerprint/$relative"
    imported=$((imported + 1))
    # Several slots can carry the same cache entry. Keep the first copy and
    # let the input fingerprint distinguish different builds of the same name.
    [[ ! -f "$target" || ! -f "$target.fingerprint.json" ]] || continue
    mkdir -p "${target%/*}"
    mv -- "$archive" "$target"
    mv -- "$sidecar" "$target.fingerprint.json"
  done
  if ((imported > 0)); then
    printf 'Closure cache from run %s: %s (%s archives)\n' "$run_id" "$artifact" "$imported"
    if [[ "$artifact" == closure-channel ]]; then sealed=true; fi
  fi
done < <(
  awk '$0 == "closure-channel" {print 1, $0}
       /^closure-work-[0-9]+-[0-9]+$/ {print 0, $0}' | sort -Vr
)

# Exit 3 lets Plan look further back for a sealed channel; the checkpoints
# collected so far are already available in the build cache.
if [[ "$sealed" == false ]]; then exit 3; fi
