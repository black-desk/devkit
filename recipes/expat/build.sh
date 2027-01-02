#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${EXPAT_VERSION:?rattler-build must provide EXPAT_VERSION}"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"

cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/config.guess" conftools/config.guess
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/config.sub" conftools/config.sub

./configure \
  --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" \
  --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/expat-${EXPAT_VERSION}" \
  --enable-shared \
  --enable-static \
  --without-docbook

make -j"${CPU_COUNT}"
make check
make DESTDIR="${DEVKIT_DESTDIR}" install pkgconfigdir="${PREFIX}/lib/devkit/lib/pkgconfig" \
  cmakedir="${PREFIX}/lib/devkit/lib/cmake/expat-${EXPAT_VERSION}"

devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
