#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

case "${DEVKIT_RUN_TESTS:-1}" in
  0 | 1) ;;
  *)
    printf 'error: DEVKIT_RUN_TESTS must be 0 or 1\n' >&2
    exit 1
    ;;
esac

: "${ZLIB_VERSION:?rattler-build must provide ZLIB_VERSION}"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"

# Upstream CMake installs CONFIG exports as well as pkg-config metadata.
# Keep build/test RUNPATH on runtime directories; install relative RUNPATH.
devkit_cmake_configure_package -S "${SRC_DIR}" -B "${SRC_DIR}/build" \
  -DCMAKE_INSTALL_INCLUDEDIR="lib/devkit/include/zlib-${ZLIB_VERSION}" \
  '-DCMAKE_INSTALL_RPATH=$ORIGIN:$ORIGIN/../lib/devkit/lib' \
  -DZLIB_BUILD_SHARED=ON -DZLIB_BUILD_STATIC=ON -DZLIB_BUILD_TESTING=ON
cmake --build "${SRC_DIR}/build" --parallel "${CPU_COUNT}"
if [[ "${DEVKIT_RUN_TESTS:-1}" == 1 ]]; then
  ctest --test-dir "${SRC_DIR}/build" --output-on-failure --parallel "${CPU_COUNT}"
fi
cmake --install "${SRC_DIR}/build"
