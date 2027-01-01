#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

# Enable SELinux context handling using the channel's versioned headers.
selinux_cflags="$("${PKG_CONFIG}" --cflags libselinux)"
# Configure still tests sort -z. Substitute the command name in updatedb so
# it finds the installed coreutils through PATH instead of the build prefix.
# Automake's test inventory check needs the build-prefix Python.
CPPFLAGS="${CPPFLAGS} ${selinux_cflags}" \
  PYTHON="${BUILD_PREFIX}/bin/python" ac_cv_path_SORT=sort \
  ./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec/findutils" \
  --localstatedir="${PREFIX}/lib/devkit/var" --with-selinux
# Configure can link libselinux even when it fails to find the headers.
grep -Fx '#define USE_SELINUX_SELINUX_H 1' config.h
make -j"${CPU_COUNT}"
# The upstream suite launches build-tree find against the channel's libselinux.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" make -j"${CPU_COUNT}" check
# Conda environments can share this Info directory across packages.
make DESTDIR="${DEVKIT_DESTDIR}" install AM_UPDATE_INFO_DIR=no
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
