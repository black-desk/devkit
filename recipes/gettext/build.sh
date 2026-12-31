#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export LDFLAGS="${LDFLAGS} -Wl,-rpath,${PREFIX}/lib/devkit/lib"
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/"config.* build-aux/
export CPP="${CC} -E"
export CPPFLAGS="${CPPFLAGS} -I${PREFIX}/lib/devkit/include/libiconv-1.18 -I${PREFIX}/lib/devkit/include/ncurses-6.6"
export CXXFLAGS="${CXXFLAGS} -I${PREFIX}/lib/devkit/include/libiconv-1.18"
export LDFLAGS="${LDFLAGS} -lgcc_s -Wl,-rpath,${SRC_DIR}/gettext-tools/src/.libs -Wl,-rpath,${SRC_DIR}/gettext-runtime/intl/.libs -Wl,-rpath,${SRC_DIR}/gettext-runtime/libasprintf/.libs -Wl,-rpath,${SRC_DIR}/libtextstyle/lib/.libs"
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
make install pkgconfigdir="${PREFIX}/lib/devkit/lib/pkgconfig" AM_LDFLAGS=-no-install
rm -f "${PREFIX}/lib/devkit/share/info/dir"
find "${PREFIX}" -name '*.la' -delete
devkit-finalize-elf "${PREFIX}"

# These private helpers live in libexec/gettext, two levels below lib/devkit.
for helper in cldr-plurals hostname urlget; do
  patchelf --set-rpath '$ORIGIN/../../lib' "${PREFIX}/lib/devkit/libexec/gettext/${helper}"
done
