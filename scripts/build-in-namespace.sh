#!/usr/bin/env bash
set -euo pipefail

# Set up the fixed build path in a mount namespace and run the build.
#
# The caller creates a per-build work directory and runs this script through
# "unshare --user --map-current-user --keep-caps --mount". The fixed path is the
# same for every build, so the compiler sees the same SOURCE_FILENAME and build
# prefix. The bind mount gives each build its own storage at that path, so
# concurrent builds of the same recipe do not collide.

if (($# < 5)); then
  echo "usage: build-in-namespace.sh FIXED_PATH WORK_DIR REAL_OUTPUT_DIR -- command..." >&2
  exit 2
fi

FIXED_PATH="$1"
WORK_DIR="$2"
REAL_OUTPUT_DIR="$3"
shift 3
[[ "$1" == "--" ]] || {
  echo "error: expected -- before the command" >&2
  exit 2
}
shift

mkdir -p "$FIXED_PATH" "$WORK_DIR/out/src_cache" "$WORK_DIR/tmp" "$WORK_DIR/home" \
  "$REAL_OUTPUT_DIR/src_cache"
mount --bind "$WORK_DIR/out" "$FIXED_PATH"
mount --bind "$REAL_OUTPUT_DIR/src_cache" "$FIXED_PATH/src_cache"

# Keep the package cache shared while giving the build a private HOME and
# temporary directory. XDG_CACHE_HOME is resolved against the caller's HOME
# before HOME is replaced.
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
export TMPDIR="$WORK_DIR/tmp"
export HOME="$WORK_DIR/home"

# The capabilities are needed only for the bind mounts above. Drop them so the
# build runs as a normal user and permission checks keep their behavior; as
# fake root, for example, a build test that expects a non-writable TMPDIR to
# fail would succeed instead.
exec setpriv --bounding-set=-all --inh-caps=-all -- "$@"
