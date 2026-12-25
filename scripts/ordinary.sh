#!/usr/bin/env bash
set -euo pipefail

# Ordinary packages: dependency-level builds, channel assembly, package tests.
#
#   ordinary.sh level N      build the recipes of plan level N into channels/ordinary
#   ordinary.sh seal         index, complete the manifest and seal the channel
#   ordinary.sh test R...    run the installed-package tests of recipes R
#
# CI runs one level per job; the levels are chained so that a level resolves
# against the archives of the levels before it. Package tests run after the
# channel is sealed, one recipe per job, against the complete channel.
# build-ordinary.sh runs the same steps serially for a local build.

ROOT="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
DEVKIT_CHANNEL="${DEVKIT_CHANNEL:-https://prefix.dev/black-desk}"
PLAN_FILE="${PLAN_FILE:-$ROOT/.build-output/affected-plan.json}"
CHANNEL="$ROOT/channels/ordinary"
MANIFEST="$CHANNEL/stage-packages.txt"
# Recipe-to-archive mapping; the archive name carries a hash that the plan
# does not know. It is a test input only and is not part of the sealed state.
PACKAGE_MAP="$CHANNEL/recipe-packages.txt"

usage() {
  echo 'usage: ordinary.sh level N | seal | test RECIPE...' >&2
  [[ $# == 0 ]] || echo "error: $1" >&2
  exit 2
}

MODE="${1:-}"
[[ -n "$MODE" ]] || usage "missing command"
shift

python3 "$ROOT/scripts/channel-artifact.py" validate-plan --plan "$PLAN_FILE"
BOOTSTRAP_REQUIRED="$(jq -r '.bootstrap_required' "$PLAN_FILE")"
if [[ "$(jq '.ordinary_recipes | length' "$PLAN_FILE")" == 0 ]]; then
  echo 'No ordinary recipes selected.' >&2
  exit 1
fi

channels() {
  printf '%s\n' "$CHANNEL"
  [[ "$BOOTSTRAP_REQUIRED" != true ]] || printf '%s\n' "$ROOT/channels/result-rebuild"
  printf '%s\n' "$DEVKIT_CHANNEL"
}

index_channel() {
  mkdir -p "$CHANNEL/linux-64" "$CHANNEL/noarch"
  rattler-index fs "$CHANNEL" --target-platform linux-64 >/dev/null
  rattler-index fs "$CHANNEL" --target-platform noarch >/dev/null
}

verify_selfhost() {
  [[ "$BOOTSTRAP_REQUIRED" != true ]] || \
    python3 "$ROOT/scripts/channel-artifact.py" verify --plan "$PLAN_FILE" \
      --channel "$ROOT/channels/result-rebuild" --stage selfhost
}

# Move a recipe's archives from its output directory into the channel.
publish_recipe() {
  local recipe="$1"
  local output_dir="$ROOT/output/$recipe"
  local subdir archive archive_count=0
  for subdir in linux-64 noarch; do
    [[ -d "$output_dir/$subdir" ]] || continue
    while IFS= read -r -d '' archive; do
      cp "$archive" "$CHANNEL/$subdir/"
      printf '%s/%s\n' "$subdir" "${archive##*/}" >>"$MANIFEST"
      printf '%s\t%s/%s\n' "$recipe" "$subdir" "${archive##*/}" >>"$PACKAGE_MAP"
      archive_count=$((archive_count + 1))
    done < <(
      find "$output_dir/$subdir" -maxdepth 1 -type f \
        \( -name '*.conda' -o -name '*.tar.bz2' \) -print0
    )
  done
  ((archive_count > 0)) || {
    printf 'error: no package archive found for recipes/%s\n' "$recipe" >&2
    return 1
  }
}

build_level() {
  local level="$1" count recipe
  count="$(jq '.ordinary_levels | length' "$PLAN_FILE")"
  [[ "$level" =~ ^[0-9]+$ ]] && ((level < count)) ||
    { echo "error: no ordinary level $level (plan has $count)" >&2; exit 1; }
  verify_selfhost
  index_channel
  local -a channel_args=()
  while IFS= read -r channel; do
    channel_args+=(--channel "$channel")
  done < <(channels)
  while IFS= read -r recipe; do
    local -a variant_args=()
    case "$recipe" in
      devkit-finalize-elf | patchelf | sysroot | llvm-libgcc | libcxx | clang | make | perl | pkgconf | openssl | ninja | cmake | zlib | zstd | ncurses | libiconv | liblzma | icu | libxml2)
        variant_args=(--variant-config "$ROOT/variants/result.yaml")
        ;;
    esac
    printf 'Building recipes/%s (level %s)\n' "$recipe" "$level"
    bash "$ROOT/scripts/build-package.sh" --recipe "$recipe" \
      --output-dir "$ROOT/output/$recipe" "${variant_args[@]}" -- "${channel_args[@]}"
    publish_recipe "$recipe"
    index_channel
  done < <(jq -r ".ordinary_levels[$level][]" "$PLAN_FILE")
}

seal_channel() {
  local archive
  index_channel
  # Levels append in build order; remove repeats without reordering.
  awk '!seen[$0]++' "$MANIFEST" >"$MANIFEST.tmp"
  mv "$MANIFEST.tmp" "$MANIFEST"
  while IFS= read -r archive; do
    [[ -f "$CHANNEL/$archive" ]] || {
      echo "error: manifest archive missing from channel: $archive" >&2
      exit 1
    }
  done <"$MANIFEST"
  # Every selected recipe must have arrived from its level job.
  local recipe
  while IFS= read -r recipe; do
    grep -q "^${recipe}$(printf '\t')" "$PACKAGE_MAP" 2>/dev/null || {
      echo "error: no archive of recipes/$recipe reached the ordinary channel" >&2
      exit 1
    }
  done < <(jq -r '.ordinary_recipes[]' "$PLAN_FILE")
  local -a input_args=()
  [[ "$BOOTSTRAP_REQUIRED" != true ]] || input_args=(--input selfhost "$ROOT/channels/result-rebuild")
  python3 "$ROOT/scripts/channel-artifact.py" seal --plan "$PLAN_FILE" \
    --channel "$CHANNEL" --stage ordinary "${input_args[@]}"
}

test_recipes() {
  (($#)) || usage "test needs at least one recipe"
  local recipe archive channel
  local -a channel_args=()
  index_channel
  while IFS= read -r channel; do
    channel_args+=(--channel "$channel")
  done < <(channels)
  for recipe in "$@"; do
    [[ -f "$PACKAGE_MAP" ]] && grep -q "^${recipe}$(printf '\t')" "$PACKAGE_MAP" || {
        echo "error: no archive recorded for recipe $recipe" >&2
        exit 1
      }
    while IFS=$'\t' read -r _ archive; do
      printf 'Testing packages of recipes/%s: %s\n' "$recipe" "$archive"
      env -u LD_LIBRARY_PATH -u LD_PRELOAD rattler-build test \
        --package-file "$CHANNEL/$archive" --no-config --channel-priority strict \
        "${channel_args[@]}"
    done < <(awk -F '\t' -v r="$recipe" '$1 == r' "$PACKAGE_MAP")
  done
}

case "$MODE" in
  level) (($# == 1)) || usage "level takes one number"; build_level "$1" ;;
  seal) (($# == 0)) || usage "seal takes no argument"; seal_channel ;;
  test) test_recipes "$@" ;;
  *) usage "unknown command: $MODE" ;;
esac
