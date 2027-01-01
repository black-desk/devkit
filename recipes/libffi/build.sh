#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

./configure --prefix="${PREFIX}" --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/libffi-3.4.8" --datarootdir="${PREFIX}/lib/devkit/share" --disable-static --disable-docs
make -j"${CPU_COUNT}"
make DESTDIR="${DEVKIT_DESTDIR}" install
devkit_finish_install
