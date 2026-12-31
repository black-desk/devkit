#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
# Give the test runner the just-built libuv. CTest uses its packaged libuv,
# so keep this search path in libuv's CMake build.
devkit_cmake_configure_package -S . -B build \
  -DCMAKE_INSTALL_INCLUDEDIR="lib/devkit/include/libuv-${LIBRARY_VERSION}" \
  -DCMAKE_BUILD_RPATH="${PWD}/build;${PREFIX}/lib/devkit/lib" \
  -DLIBUV_BUILD_SHARED=ON -DLIBUV_BUILD_TESTS=ON -DBUILD_TESTING=ON
# The default build also compiles a static test runner and benchmarks. Build
# both packaged libraries and only the test runner selected by CTest below.
cmake --build build --target uv uv_a uv_run_tests --parallel "${CPU_COUNT}"
# The installed-package probe covers external consumers of the static archive.
ctest --test-dir build -R '^uv_test$' --output-on-failure
cmake --install build
