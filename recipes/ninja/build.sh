#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export LDFLAGS="${LDFLAGS} -pthread -lgcc_s"
# Use the release-generated lexer instead of requiring re2c to regenerate it.
# GoogleTest comes from the pinned recipe source; FetchContent stays offline.
devkit_cmake_configure_package -S . -B build \
  -DRE2C=RE2C-NOTFOUND -DBUILD_TESTING=ON \
  -DFETCHCONTENT_SOURCE_DIR_GOOGLETEST="${SRC_DIR}/test-googletest" \
  -DFETCHCONTENT_FULLY_DISCONNECTED=ON -DINSTALL_GTEST=OFF -DBUILD_GMOCK=OFF
cmake --build build --parallel "${CPU_COUNT}"
ctest --test-dir build --output-on-failure
devkit_cmake_install build
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
