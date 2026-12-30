#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
export LDFLAGS="${LDFLAGS} -Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

# Upstream runs the freshly built scdoc to generate its own man pages.
export SOURCE_DATE_EPOCH=1708128000 # 2024-02-17 UTC, upstream release archive
make -j"${CPU_COUNT}" LDFLAGS="${LDFLAGS}" PREFIX="${PREFIX}"
make install LDFLAGS="${LDFLAGS}" PREFIX="${PREFIX}" \
  MANDIR="${PREFIX}/lib/devkit/share/man" PCDIR="${PREFIX}/lib/devkit/lib/pkgconfig"

# Post-link exception: the upstream Makefile uses the same linker flags for build and install.
# Normalize newly installed ELF to relative channel RUNPATH.
# TODO: upstream separate build/install RUNPATH support.
devkit-finalize-elf "${PREFIX}"
