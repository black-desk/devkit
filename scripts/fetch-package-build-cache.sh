#!/usr/bin/env bash
set -euo pipefail

run_id="$1"
destination="$(realpath -m "$2")"
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT

mkdir -p "$destination"
while IFS= read -r name; do
  case "$name" in
    build-cache-*) ;;
    level-inputs) [[ "${3:-}" == inherit ]] || continue ;;
    *) continue ;;
  esac
  rm -rf -- "$scratch"/*
  if ! gh run download "$run_id" --name "$name" --dir "$scratch" </dev/null; then
    continue
  fi
  if [[ "$name" != level-inputs ]]; then
    # Cache exports are immutable deltas. Newer artifacts win when they
    # already supplied this fingerprint and output.
    mkdir -p "$scratch/cache"
    tar --extract --file "$scratch/cache.tar" --directory "$scratch/cache"
  fi
  if [[ -d "$scratch/cache" ]]; then
    cp -a --update=none "$scratch/cache/." "$destination/"
    printf 'Package cache from run %s: %s\n' "$run_id" "$name"
  fi
done < <(
  # A verification or build recorded in this run takes precedence over its
  # inherited input cache.
  awk '/^build-cache-/ {print} $0 == "level-inputs" {inherit=1}
       END {if (inherit) print "level-inputs"}'
)
