#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export LDFLAGS="${LDFLAGS} -lgcc_s"
# The CLI's gzip support uses FindZLIB. Give it the channel library and its
# versioned header directory as a pair.
devkit_cmake_configure_package -S build/cmake -B devkit-build-tree \
  -DCMAKE_INSTALL_INCLUDEDIR="lib/devkit/include/zstd-${LIBRARY_VERSION}" \
  -DZSTD_BUILD_STATIC=ON -DZSTD_BUILD_SHARED=ON \
  -DZSTD_PROGRAMS_LINK_SHARED=ON -DZSTD_ZLIB_SUPPORT=ON \
  -DZLIB_INCLUDE_DIR="${PREFIX}/lib/devkit/include/zlib-1.3.2" \
  -DZLIB_LIBRARY="${PREFIX}/lib/devkit/lib/libz.so" \
  -DZSTD_BUILD_TESTS=ON
cmake --build devkit-build-tree --parallel "${CPU_COUNT}"
ctest --test-dir devkit-build-tree --output-on-failure --parallel "${CPU_COUNT}"
devkit_cmake_install devkit-build-tree
make -C contrib/pzstd -j"${CPU_COUNT}" LDFLAGS="${LDFLAGS}" all
install -m 0755 contrib/pzstd/pzstd "${DEVKIT_INSTALL_PREFIX}/bin/pzstd"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
