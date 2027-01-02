#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

# GMP installs its header and library in separate private directories.
gmp_include="$("${PKG_CONFIG}" --variable=includedir gmp)"
gmp_lib="$("${PKG_CONFIG}" --variable=libdir gmp)"
# Configure executes a probe that compares the GMP header and library versions.
LD_LIBRARY_PATH="${gmp_lib}" ./configure --prefix="${PREFIX}" \
  --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/mpfr-${PKG_VERSION}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --with-gmp-include="${gmp_include}" --with-gmp-lib="${gmp_lib}"
make -j"${CPU_COUNT}"
# The upstream tests load the channel's GMP with the build-tree MPFR.
LD_LIBRARY_PATH="${gmp_lib}" make -j"${CPU_COUNT}" check
# Leave the shared Info index to the environment's package manager.
make DESTDIR="${DEVKIT_DESTDIR}" install AM_UPDATE_INFO_DIR=no
# Libtool's archive records the build-time install directory.
rm -f "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/libmpfr.la"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
