#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
devkit_cmake_configure_package -S . -B build \
  -DCMAKE_INSTALL_INCLUDEDIR="lib/devkit/include/lzo-${LIBRARY_VERSION}" \
  -DENABLE_SHARED=ON -DENABLE_STATIC=ON
cmake --build build --parallel "${CPU_COUNT}"
ctest --test-dir build --output-on-failure
devkit_cmake_install build
devkit_finish_install
