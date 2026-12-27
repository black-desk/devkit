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
fingerprint_tables=()
while (($#)); do
  case "$1" in
    --recipe | --output-dir | --variant-config | --fingerprint-table)
      (($# >= 2)) || { echo "error: $1 needs a value" >&2; exit 2; }
      case "$1" in
        --recipe) RECIPE="$2" ;;
        --output-dir) OUTPUT_DIR="$2" ;;
        --variant-config) VARIANT_CONFIG="$2" ;;
        --fingerprint-table) fingerprint_tables+=("$2") ;;
      esac
      shift
      ;;
    --)
      shift
      break
      ;;
    *) echo "usage: build-package.sh --recipe NAME --output-dir DIR [--variant-config FILE] [--fingerprint-table PATH] -- [rattler-build build args]" >&2; exit 2 ;;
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
if [[ -n "$VARIANT_CONFIG" ]]; then
  # The fingerprint render runs from another directory; the variant file
  # must reach it as an absolute path, as the build itself sees it.
  VARIANT_CONFIG="$(realpath -m "$VARIANT_CONFIG")"
  variant_args=(--variant-config "$VARIANT_CONFIG")
fi

# Build in a fixed absolute path. Every build then sees the same build prefix
# and the same SOURCE_FILENAME, so ThinLTO module hashes do not depend on the
# output directory. A mount namespace gives each build its own storage at that
# path, so concurrent builds of the same recipe do not collide. The namespace
# maps the calling user to itself; the mount capabilities are dropped before
# the build runs, so build-tree tests see normal file permissions.
FIXED_BUILD_PATH="${DEVKIT_FIXED_BUILD_PATH:-/tmp/devkit-build/out}"
FIXED_BUILD_PATH="$(realpath -m "$FIXED_BUILD_PATH")"
if ! unshare --user --map-current-user --keep-caps --mount --propagation private true 2>/dev/null; then
  printf 'error: unprivileged user namespaces are unavailable\n' >&2
  printf '       on Ubuntu 24.04 run: sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0\n' >&2
  exit 1
fi

mkdir -p "$OUTPUT_DIR/src_cache"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
mkdir -p "$FIXED_BUILD_PATH"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/devkit-build-XXXXXX")"

cleanup() {
  local code=$?
  if ((code != 0)) || [[ "${DEVKIT_KEEP_BUILD:-0}" == 1 ]]; then
    printf 'build work directory kept: %s\n' "$WORK" >&2
  else
    rm -rf "$WORK"
  fi
  exit "$code"
}
trap cleanup EXIT

set +e
unshare --user --map-current-user --keep-caps --mount --propagation private -- \
  bash "$ROOT/scripts/build-in-namespace.sh" \
  "$FIXED_BUILD_PATH" "$WORK" "$OUTPUT_DIR" -- \
  "$RBT" build \
  --recipe "$ROOT/recipes/$RECIPE/recipe.yaml" \
  --target-platform linux-64 \
  --no-config \
  --test skip \
  --channel-priority strict \
  --no-build-id \
  "${variant_args[@]}" \
  --output-dir "$FIXED_BUILD_PATH" \
  "$@"
code=$?
set -e

# Export the build log and archives from the per-build directory to the real
# output directory. The build directory and the package cache stay in the
# per-build directory and are removed with it.
if [[ -f "$WORK/out/rattler-build-log.txt" ]]; then
  cp "$WORK/out/rattler-build-log.txt" "$OUTPUT_DIR/rattler-build-log.txt"
fi
if ((code != 0)); then
  exit "$code"
fi
for subdir in linux-64 noarch; do
  compgen -G "$WORK/out/$subdir/*.conda" >/dev/null || continue
  mkdir -p "$OUTPUT_DIR/$subdir"
  cp "$WORK/out/$subdir/"*.conda "$OUTPUT_DIR/$subdir/"
done

# Rattler-build records the build time in the archive; normalize it to a fixed
# epoch. The build prefix is already the same for every build because the build
# runs at a fixed path, and it is the placeholder that the installer replaces
# with the install prefix, so no path rewriting is needed. The .conda format is
# the only one built.
mapfile -d '' -t archives < <(
  find "$OUTPUT_DIR" -maxdepth 2 -type f -name '*.conda' -print0
)
if ((${#archives[@]})); then
  python3 "$ROOT/scripts/normalize-timestamps.py" "${archives[@]}"
fi

# Fingerprint every archive from a fresh render of the same recipe against the
# same channels and variant. The sidecar travels beside the archive: the
# levels after this one look the dependencies up in it, and the publish job
# merges the sidecars into the channel's manifest.
if ((${#fingerprint_tables[@]})); then
  for archive in "${archives[@]}"; do
    DEVKIT_RENDER_DIR="$WORK/out/render" bash "$ROOT/scripts/dependency-graph/graph" \
      fingerprints sidecar --archive "$archive" --recipe-dir "$ROOT/recipes/$RECIPE" \
      "${variant_args[@]}" "$@" --tables "${fingerprint_tables[@]}"
  done
fi
