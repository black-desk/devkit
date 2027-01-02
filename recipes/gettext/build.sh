#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/"config.* build-aux/
export CPP="${CC} -E"
export CPPFLAGS="${CPPFLAGS} -I${PREFIX}/lib/devkit/include/libiconv-1.18 -I${PREFIX}/lib/devkit/include/ncurses-6.6"
export CXXFLAGS="${CXXFLAGS} -I${PREFIX}/lib/devkit/include/libiconv-1.18"
export LDFLAGS="${LDFLAGS} -lgcc_s"
# Match conda-forge 0.25.1's native tool/library feature configuration.
# Release scripts and parsers are pre-generated; no autoreconf is required.
./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" --includedir="${PREFIX}/lib/devkit/include/gettext-${LIBRARY_VERSION}" \
  --with-libiconv-prefix="${PREFIX}/lib/devkit" --disable-static --disable-csharp \
  --disable-dependency-tracking --disable-java --disable-native-java \
  --disable-openmp --enable-fast-install --without-emacs
make -j"${CPU_COUNT}" AM_LDFLAGS=-no-install
# The build already embeds build-tree RUNPATH. Do not propagate the Libtool-only
# option into autopoint's generated ordinary C example through MAKEFLAGS.
make check
make DESTDIR="${DEVKIT_DESTDIR}" install pkgconfigdir="${PREFIX}/lib/devkit/lib/pkgconfig" AM_LDFLAGS=-no-install
rm -f "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/info/dir"
find "${DEVKIT_INSTALL_PREFIX}" -name '*.la' -delete
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"

# These private helpers live in libexec/gettext, two levels below lib/devkit.
for helper in cldr-plurals hostname urlget; do
  patchelf --set-rpath '$ORIGIN/../../lib' "${DEVKIT_INSTALL_PREFIX}/lib/devkit/libexec/gettext/${helper}"
done
devkit_finish_install
