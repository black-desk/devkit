#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/"config.* build-aux/m4-autogen/
# Use the channel Perl for upstream's generators instead of a host Perl.
export PERL="${BUILD_PREFIX}/bin/perl"
test -x "${PERL}"
# Match conda-forge's main libxcrypt output; libcrypt.so.1 is a separate ABI.
./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/libxcrypt-${LIBRARY_VERSION}" \
  --disable-static --enable-hashes=strong,glibc \
  --enable-obsolete-api=no --disable-failure-tokens
make -j"${CPU_COUNT}"
make check -j"${CPU_COUNT}"
make DESTDIR="${DEVKIT_DESTDIR}" install pkgconfigdir="${PREFIX}/lib/devkit/lib/pkgconfig" -j"${CPU_COUNT}"
rm -f "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/libcrypt.la"
devkit_finish_install
