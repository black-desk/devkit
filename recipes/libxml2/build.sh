#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
unset LD_LIBRARY_PATH LD_PRELOAD
# Python bindings are disabled below. Clear the interpreter variable
# injected by the build environment before upstream's Python checks.
unset PYTHON
export CPPFLAGS="${CPPFLAGS} -I${PREFIX}/lib/devkit/include/libiconv-1.18 -I${PREFIX}/lib/devkit/include/zlib-1.3.2"
export LDFLAGS="${LDFLAGS} -lgcc_s -liconv"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/config.guess" config.guess
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/config.sub" config.sub
# FTP and LZMA were removed upstream before/in 2.15; the forge recipe's old
# options no longer enable them. --with-tls means thread-local storage.
# Configure runs a linked probe that loads the channel's libiconv.so.2.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" ./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" --includedir="${PREFIX}/lib/devkit/include/libxml2-${LIBRARY_VERSION}" --with-iconv --with-zlib --with-icu \
  --with-legacy --with-python=no --with-tls --enable-static=no \
  --with-schematron=yes
make -j"${CPU_COUNT}"
# The Libtool wrappers find the new libxml2 in .libs. The library itself
# needs the channel's libicuuc.so.78 when the test programs load it.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" make check
make DESTDIR="${DEVKIT_DESTDIR}" install configbindir="${PREFIX}/lib/devkit/libexec/libxml2/bin" \
  pkgconfigdir="${PREFIX}/lib/devkit/lib/pkgconfig" \
  cmakedir="${PREFIX}/lib/devkit/lib/cmake/libxml2"
rm -f "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/libxml2.la"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
