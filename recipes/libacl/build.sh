#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

attr_cflags="$("${PKG_CONFIG}" --cflags libattr)"
CPPFLAGS="${CPPFLAGS} ${attr_cflags}" ./configure --prefix="${PREFIX}" \
  --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/${PKG_NAME}-${PKG_VERSION}" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --datarootdir="${PREFIX}/lib/devkit/share"
make -j"${CPU_COUNT}"
make -j"${CPU_COUNT}" check
make install
# Libtool's archive records the build-time install directory.
rm -f "${PREFIX}/lib/devkit/lib/${PKG_NAME}.la"
devkit-finalize-elf "${PREFIX}"
