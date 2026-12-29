#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export PATH="${BUILD_PREFIX}/bin:${PATH}"
# Match the seed's threaded shared/tool configuration; also retain static content.
# The seed does not enable the GoogleTest-dependent upstream test executable.
devkit_cmake_configure_package -S . -B build \
  -DCMAKE_INSTALL_INCLUDEDIR="lib/devkit/include/c-ares-${LIBRARY_VERSION}" \
  '-DCMAKE_INSTALL_RPATH=$ORIGIN:$ORIGIN/../lib/devkit/lib' \
  -DCARES_SHARED=ON -DCARES_STATIC=ON -DCARES_STATIC_PIC=ON -DCARES_THREADS=ON
cmake --build build --parallel "${CPU_COUNT}"
cmake --install build
