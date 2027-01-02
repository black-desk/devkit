#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

readline_cflags="$("${PKG_CONFIG}" --cflags readline)"
# Bash's Readline probe runs a linked executable. Make the separately
# packaged Readline and tinfo available for configure and the upstream tests.
CPPFLAGS="${CPPFLAGS} ${readline_cflags}" LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" \
  ./configure --prefix="${PREFIX}" \
  --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/bash-${PKG_VERSION}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --with-installed-readline --with-curses
make -j"${CPU_COUNT}"
# Configure can fall back to the bundled Readline when its probe fails.
"${READELF}" -d bash | grep -F '[libreadline.so.8]'
# The new Bash needs Readline and tinfo before finalization.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" make check
make DESTDIR="${DEVKIT_DESTDIR}" install
# Upstream updates the shared Info index when install-info is available.
rm -f "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/info/dir"
# The loadable builtin examples' Makefiles refer to the build tree and its
# compiler. Keep the installed modules and headers without those examples.
rm -f "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/bash/Makefile.inc" \
  "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/bash/Makefile.sample"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
