#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
devkit_cmake_configure_package -S . -B build \
  -DCMAKE_INSTALL_INCLUDEDIR="lib/devkit/include/lzo-${LIBRARY_VERSION}" \
  '-DCMAKE_INSTALL_RPATH=$ORIGIN:$ORIGIN/../lib/devkit/lib' \
  -DENABLE_SHARED=ON -DENABLE_STATIC=ON
cmake --build build --parallel "${CPU_COUNT}"
ctest --test-dir build --output-on-failure
cmake --install build
