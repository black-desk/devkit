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
: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export LDFLAGS="${LDFLAGS} -pthread -lgcc_s"
# Upstream disables its tests when the GoogleTest submodule is missing. Build
# the pinned GoogleTest source into a temporary prefix for find_package(GTest).
cmake -S test-googletest -B gtest-build -G Ninja \
  -DCMAKE_PREFIX_PATH="${PREFIX}/lib/devkit" \
  -DCMAKE_INSTALL_PREFIX="${SRC_DIR}/gtest-install" \
  -DCMAKE_CXX_COMPILER="${CXX}" -DCMAKE_CXX_FLAGS="${CXXFLAGS}" \
  -DCMAKE_AR="${AR}" -DCMAKE_RANLIB="${RANLIB}" \
  -DCMAKE_EXE_LINKER_FLAGS="${LDFLAGS}" -DBUILD_SHARED_LIBS=OFF
cmake --build gtest-build --target install --parallel "${CPU_COUNT}"
devkit_cmake_configure_package -S . -B build \
  -DCMAKE_INSTALL_INCLUDEDIR="lib/devkit/include/cppdap-${LIBRARY_VERSION}" \
  '-DCMAKE_INSTALL_RPATH=$ORIGIN:$ORIGIN/../lib/devkit/lib' \
  -DBUILD_SHARED_LIBS=ON -DCPPDAP_USE_EXTERNAL_JSONCPP_PACKAGE=ON \
  -Djsoncpp_DIR="${PREFIX}/lib/devkit/lib/cmake/jsoncpp" \
  -DCPPDAP_BUILD_TESTS=ON -DCPPDAP_USE_EXTERNAL_GTEST_PACKAGE=ON \
  -DGTest_DIR="${SRC_DIR}/gtest-install/lib/cmake/GTest"
cmake --build build --parallel "${CPU_COUNT}"
if [[ "${DEVKIT_RUN_TESTS:-1}" == 1 ]]; then
  ctest --test-dir build --output-on-failure
fi
cmake --install build
# Upstream exports one CMake target for either linkage. Install the shared
# target's metadata and copy only the archive from the second build.
devkit_cmake_configure_package -S . -B static-build \
  -DCMAKE_INSTALL_INCLUDEDIR="lib/devkit/include/cppdap-${LIBRARY_VERSION}" \
  -DBUILD_SHARED_LIBS=OFF -DCPPDAP_USE_EXTERNAL_JSONCPP_PACKAGE=ON \
  -Djsoncpp_DIR="${PREFIX}/lib/devkit/lib/cmake/jsoncpp"
cmake --build static-build --parallel "${CPU_COUNT}"
install -m644 static-build/libcppdap.a "${PREFIX}/lib/devkit/lib/libcppdap.a"
