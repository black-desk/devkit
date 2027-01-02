#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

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
make DESTDIR="${DEVKIT_DESTDIR}" install
# Libtool's archive records the build-time install directory.
rm -f "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/${PKG_NAME}.la"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
