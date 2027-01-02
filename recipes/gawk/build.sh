#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

# The configure probes need the channel's versioned include directories.
dependency_cflags="$("${PKG_CONFIG}" --cflags gmp mpfr readline)"
# The Readline configure probe runs a linked executable before installation.
CPPFLAGS="${CPPFLAGS} ${dependency_cflags}" \
  LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" ./configure --prefix="${PREFIX}" \
  --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/gawk-${PKG_VERSION}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec"
make -j"${CPU_COUNT}"
grep -Fx '#define HAVE_MPFR 1' config.h
grep -Fx '#define HAVE_LIBREADLINE 1' config.h
# The upstream tests run the build-tree gawk with channel GMP, MPFR and Readline.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" make check
# Leave the shared Info index to the environment's package manager.
make DESTDIR="${DEVKIT_DESTDIR}" install AM_UPDATE_INFO_DIR=no
# Gawk loads the shared modules directly. Libtool archives carry build paths.
rm -f "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/gawk/"*.la
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
# Extensions live one level below the private libraries. The MPFR-enabled
# intdiv and rwarray modules load GMP and MPFR from that parent directory.
for module in "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/gawk/"*.so; do
  patchelf --set-rpath '$ORIGIN/..' "${module}"
done
devkit_finish_install
