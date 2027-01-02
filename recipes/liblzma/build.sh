#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export LDFLAGS="${LDFLAGS} -lgcc_s"
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/config.guess" build-aux/config.guess
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/config.sub" build-aux/config.sub
# Preserve conda-forge's default codec/filter/threading configuration.
./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" --includedir="${PREFIX}/lib/devkit/include/liblzma-${LIBRARY_VERSION}"
make -j"${CPU_COUNT}"
make check
# This seed dependency is the library; test the tools upstream but install
# only the library/development files in the channel package.
make -C src/liblzma DESTDIR="${DEVKIT_DESTDIR}" install pkgconfigdir="${PREFIX}/lib/devkit/lib/pkgconfig"
rm -f "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/liblzma.la"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
