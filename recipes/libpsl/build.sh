#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/"config.* .
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"
unset PYTHON
# The ICU backend needs the channel's versioned ICU include directory.
export CPPFLAGS="${CPPFLAGS} $(${PKG_CONFIG} --cflags icu-uc)"
# The release contains these generated files. Upstream configure explicitly
# requires Python only if any are absent; keep all built-in data and tests.
test -f src/suffixes_dafsa.h
test -f tests/psl.dafsa
test -f tests/psl_ascii.dafsa
./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" --includedir="${PREFIX}/lib/devkit/include/libpsl-${LIBRARY_VERSION}" \
  --enable-runtime=libicu --enable-builtin --disable-static
make -j"${CPU_COUNT}"
# The test programs load the build-tree libpsl, which needs the channel's libicuuc.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" make check
make DESTDIR="${DEVKIT_DESTDIR}" install pkgconfigdir="${PREFIX}/lib/devkit/lib/pkgconfig"
rm -f "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/libpsl.la"
# The seed carrier excludes this Python data-regeneration helper too.
# Retain the compiled library, built-in data and native psl command.
rm -f "${DEVKIT_INSTALL_PREFIX}/bin/psl-make-dafsa" "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/man/man1/psl-make-dafsa.1"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
