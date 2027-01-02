#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

dependency_cflags="$("${PKG_CONFIG}" --cflags libacl libselinux)"
CPPFLAGS="${CPPFLAGS} ${dependency_cflags}" ./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" --enable-acl --with-selinux
make -j"${CPU_COUNT}"
# Configure can continue without SELinux support when a probe fails.
"${READELF}" -d sed/sed | grep -F '[libselinux.so.1]'
# The upstream tests run the build-tree sed with libacl and libselinux.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" make -j"${CPU_COUNT}" check
# Leave the shared Info index to the installer that manages the environment.
make DESTDIR="${DEVKIT_DESTDIR}" install AM_UPDATE_INFO_DIR=no
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
