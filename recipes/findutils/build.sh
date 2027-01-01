#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

# Configure still tests sort -z. Substitute the command name in updatedb so
# it finds the installed coreutils through PATH instead of the build prefix.
# Automake's test inventory check needs the build-prefix Python.
PYTHON="${BUILD_PREFIX}/bin/python" ac_cv_path_SORT=sort \
  ./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec/findutils" \
  --localstatedir="${PREFIX}/lib/devkit/var"
make -j"${CPU_COUNT}"
make -j"${CPU_COUNT}" check
# Conda environments can share this Info directory across packages.
make install AM_UPDATE_INFO_DIR=no
devkit-finalize-elf "${PREFIX}"
