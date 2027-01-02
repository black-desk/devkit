#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

# Upstream runs the freshly built scdoc to generate its own man pages.
export SOURCE_DATE_EPOCH=1708128000 # 2024-02-17 UTC, upstream release archive
make -j"${CPU_COUNT}" LDFLAGS="${LDFLAGS}" PREFIX="${PREFIX}"
make DESTDIR="${DEVKIT_DESTDIR}" install LDFLAGS="${LDFLAGS}" PREFIX="${PREFIX}" \
  MANDIR="${PREFIX}/lib/devkit/share/man" PCDIR="${PREFIX}/lib/devkit/lib/pkgconfig"
devkit_finish_install
