#!/usr/bin/env bash
set -euo pipefail

# Build one recipe into its own output directory.
#
# This is the only place that calls "rattler-build build"; the bootstrap
# stage driver and the ordinary build use the same definition. Package tests
# (tests: sections) are always skipped here and run later against a complete
# channel with "rattler-build test". Source build-tree tests stay with the
# build and honor DEVKIT_RUN_TESTS.

ROOT="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

RECIPE='' OUTPUT_DIR='' VARIANT_CONFIG=''
while (($#)); do
  case "$1" in
    --recipe | --output-dir | --variant-config)
      (($# >= 2)) || { echo "error: $1 needs a value" >&2; exit 2; }
      case "$1" in
        --recipe) RECIPE="$2" ;;
        --output-dir) OUTPUT_DIR="$2" ;;
        --variant-config) VARIANT_CONFIG="$2" ;;
      esac
      shift
      ;;
    --)
      shift
      break
      ;;
    *) echo "usage: build-package.sh --recipe NAME --output-dir DIR [--variant-config FILE] -- [rattler-build build args]" >&2; exit 2 ;;
  esac
  shift
done
[[ -n "$RECIPE" && -n "$OUTPUT_DIR" ]] || {
  echo 'usage: build-package.sh --recipe NAME --output-dir DIR [--variant-config FILE] -- [rattler-build build args]' >&2
  exit 2
}

if [[ -n "${RATTLER_BUILD:-}" ]]; then
  RBT="$RATTLER_BUILD"
else
  RBT="$(command -v rattler-build)" || {
    printf 'error: rattler-build not found in PATH; set RATTLER_BUILD to its absolute path\n' >&2
    exit 1
  }
fi

# Keep the recipe's source cache at its stable path; archives, logs and
# temporary build directories are recreated for this build.
python3 "$ROOT/scripts/clean-build-outputs.py" "$OUTPUT_DIR"

variant_args=()
[[ -z "$VARIANT_CONFIG" ]] || variant_args=(--variant-config "$VARIANT_CONFIG")
DEVKIT_RUN_TESTS="${DEVKIT_RUN_TESTS:-0}" "$RBT" build \
  --recipe "$ROOT/recipes/$RECIPE/recipe.yaml" \
  --target-platform linux-64 \
  --no-config \
  --test skip \
  --channel-priority strict \
  "${variant_args[@]}" \
  --output-dir "$OUTPUT_DIR" \
  "$@"

# Rattler-build embeds the build directory in text files and paths.json. The
# build directory varies between builds, so rewrite the prefix to a fixed
# placeholder and normalize archive timestamps; a rebuild of the same inputs
# then produces the same archive. The .conda format is the only one built.
mapfile -d '' -t archives < <(
  find "$OUTPUT_DIR" -maxdepth 2 -type f -name '*.conda' -print0
)
if ((${#archives[@]})); then
  python3 "$ROOT/scripts/normalize-prefix.py" \
    --output-dir "$OUTPUT_DIR" "${archives[@]}"
fi
