#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

# Readline's shared objects need their own dependency on the channel's tinfo.
./configure --prefix="${PREFIX}" \
  --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/readline-${LIBRARY_VERSION}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --with-curses --with-shared-termcap-library=-ltinfo
make -j"${CPU_COUNT}"
make DESTDIR="${DEVKIT_DESTDIR}" install
# Upstream updates the shared Info index when install-info is available.
rm -f "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/info/dir"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
