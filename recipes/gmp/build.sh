#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

# Keep CPU-specific assembly behind GMP's runtime dispatch.
./configure --prefix="${PREFIX}" --build="${SYSROOT_TRIPLET}" --enable-fat \
  --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/gmp-${LIBRARY_VERSION}" \
  --datarootdir="${PREFIX}/lib/devkit/share"
make -j"${CPU_COUNT}"
make -j"${CPU_COUNT}" check
# The generated gmp.h is architecture-specific and uses includeexecdir.
# Leave the shared Info index to the installer that manages the environment.
make DESTDIR="${DEVKIT_DESTDIR}" install includeexecdir="${PREFIX}/lib/devkit/include/gmp-${LIBRARY_VERSION}" \
  AM_UPDATE_INFO_DIR=no
# Libtool's archive contains the original install prefix.
rm -f "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/libgmp.la"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
