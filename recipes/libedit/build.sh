#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/"config.* .
# Use the channel ncurses headers in their versioned root and its nested
# ncurses directory. Configure checks the conventional header spellings.
export CPPFLAGS="${CPPFLAGS} -I${PREFIX}/lib/devkit/include/ncurses-6.6 -I${PREFIX}/lib/devkit/include/ncurses-6.6/ncurses"
# Match the seed's shared-only library configuration.
./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" --includedir="${PREFIX}/lib/devkit/include/libedit-${LIBRARY_VERSION}" --disable-static
make -j"${CPU_COUNT}"
make check
make DESTDIR="${DEVKIT_DESTDIR}" install pkgconfigdir="${PREFIX}/lib/devkit/lib/pkgconfig"
# The seed also avoids the manual-page name shared with readline.
rm -f "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/man/man3/history.3" "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/libedit.la"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
