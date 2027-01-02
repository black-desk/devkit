#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
devkit_cmake_configure_package -S . -B build \
  -DCMAKE_INSTALL_INCLUDEDIR="lib/devkit/include/libuv-${LIBRARY_VERSION}" \
  -DLIBUV_BUILD_SHARED=ON -DLIBUV_BUILD_TESTS=ON -DBUILD_TESTING=ON
# The default build also compiles a static test runner and benchmarks. Build
# both packaged libraries and only the test runner selected by CTest below.
cmake --build build --target uv uv_a uv_run_tests --parallel "${CPU_COUNT}"
ctest --test-dir build -R '^uv_test$' --output-on-failure
devkit_cmake_install build
devkit_finish_install
