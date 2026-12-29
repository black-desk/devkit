#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

# The closure builds skip the upstream suites; standalone builds run them by default.
case "${DEVKIT_RUN_TESTS:-1}" in
  0 | 1) ;;
  *)
    printf 'error: DEVKIT_RUN_TESTS must be 0 or 1\n' >&2
    exit 1
    ;;
esac
: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export PATH="${BUILD_PREFIX}/bin:${PATH}"
export CFLAGS="${DEVKIT_CLANG_FLAGS} -O2 -fPIC"
# clang.cfg already selects libc++ headers. Adding a second copy from the
# native host prefix breaks C wrapper include_next. Both prefixes select
# the same libc++ package from the completed input generation.
export CXXFLAGS="${CFLAGS}"
export CPPFLAGS="${DEVKIT_CLANG_FLAGS}"
export LDFLAGS="${DEVKIT_CLANG_FLAGS} -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib"
export LDFLAGS="${LDFLAGS} -pthread -lgcc_s"
# Use the release-generated lexer instead of requiring re2c to regenerate it.
# GoogleTest comes from the pinned recipe source; FetchContent stays offline.
devkit_cmake_configure_package -S . -B build \
  '-DCMAKE_INSTALL_RPATH=$ORIGIN/../lib/devkit/lib' \
  -DRE2C=RE2C-NOTFOUND -DBUILD_TESTING=ON \
  -DFETCHCONTENT_SOURCE_DIR_GOOGLETEST="${SRC_DIR}/test-googletest" \
  -DFETCHCONTENT_FULLY_DISCONNECTED=ON -DINSTALL_GTEST=OFF -DBUILD_GMOCK=OFF
cmake --build build --parallel "${CPU_COUNT}"
if [[ "${DEVKIT_RUN_TESTS:-1}" == 1 ]]; then
  ctest --test-dir build --output-on-failure
fi
cmake --install build
