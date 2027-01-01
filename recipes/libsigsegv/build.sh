#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

# The release builds only a static archive by default. Also provide its
# shared ABI so consumers can declare a separate runtime dependency.
./configure --prefix="${PREFIX}" --enable-shared \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/${PKG_NAME}-${PKG_VERSION}"
make -j"${CPU_COUNT}"
make -j"${CPU_COUNT}" check
make install
# Libtool's archive records the build-time install directory.
rm -f "${PREFIX}/lib/devkit/lib/libsigsegv.la"
devkit-finalize-elf "${PREFIX}"
