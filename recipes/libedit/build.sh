#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

case "${DEVKIT_RUN_TESTS:-1}" in
  0 | 1) ;;
  *)
    printf 'error: DEVKIT_RUN_TESTS must be 0 or 1\n' >&2
    exit 1
    ;;
esac
: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export LDFLAGS="${LDFLAGS} -Wl,-rpath,${PREFIX}/lib/devkit/lib"
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/"config.* .
# Use the channel ncurses headers in their versioned root and its nested
# ncurses directory. Configure checks the conventional header spellings.
export CPPFLAGS="${CPPFLAGS} -I${PREFIX}/lib/devkit/include/ncurses-6.6 -I${PREFIX}/lib/devkit/include/ncurses-6.6/ncurses"
export LDFLAGS="${LDFLAGS} -Wl,-rpath,${SRC_DIR}/src/.libs"
# Match the seed's shared-only library configuration.
./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" --includedir="${PREFIX}/lib/devkit/include/libedit-${LIBRARY_VERSION}" --disable-static
make -j"${CPU_COUNT}" AM_LDFLAGS=-no-install
if [[ "${DEVKIT_RUN_TESTS:-1}" == 1 ]]; then
  make check AM_LDFLAGS=-no-install
fi
make install pkgconfigdir="${PREFIX}/lib/devkit/lib/pkgconfig" AM_LDFLAGS=-no-install
# The seed also avoids the manual-page name shared with readline.
rm -f "${PREFIX}/lib/devkit/share/man/man3/history.3" "${PREFIX}/lib/devkit/lib/libedit.la"
# Post-link exception: Libtool -no-install avoids loader wrappers for tests but does not provide separate build and install RUNPATH settings.
# TODO: replace with target-specific upstream install/relink support.
devkit-finalize-elf "${PREFIX}"
