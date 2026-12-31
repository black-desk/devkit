#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${EXPAT_VERSION:?rattler-build must provide EXPAT_VERSION}"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export LDFLAGS="${LDFLAGS} -Wl,-rpath,${PREFIX}/lib/devkit/lib"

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
make install pkgconfigdir="${PREFIX}/lib/devkit/lib/pkgconfig" \
  cmakedir="${PREFIX}/lib/devkit/lib/cmake/expat-${EXPAT_VERSION}"

devkit-finalize-elf "${PREFIX}"

# The shared library uses only glibc. The installed command needs RUNPATH.
patchelf --remove-rpath "$(realpath "${PREFIX}/lib/devkit/lib/libexpat.so.1")"
