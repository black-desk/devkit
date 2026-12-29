#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export PATH="${BUILD_PREFIX}/bin:${PATH}"
export CFLAGS="${DEVKIT_CLANG_FLAGS} -O2 -fPIC"
export CXXFLAGS="${CFLAGS}"
export CPPFLAGS=""
export LDFLAGS="${DEVKIT_CLANG_FLAGS} -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib -Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib"
export PKG_CONFIG="${BUILD_PREFIX}/bin/pkg-config"
export PKG_CONFIG_LIBDIR="${PREFIX}/lib/devkit/lib/pkgconfig"
export PKG_CONFIG_PATH="${PKG_CONFIG_LIBDIR}"

# Upstream runs the freshly built scdoc to generate its own man pages.
export SOURCE_DATE_EPOCH=1708128000 # 2024-02-17 UTC, upstream release archive
make -j"${CPU_COUNT}" LDFLAGS="${LDFLAGS}" PREFIX="${PREFIX}"
make install LDFLAGS="${LDFLAGS}" PREFIX="${PREFIX}" \
  MANDIR="${PREFIX}/lib/devkit/share/man" PCDIR="${PREFIX}/lib/devkit/lib/pkgconfig"

# Post-link exception: the upstream Makefile uses the same linker flags for build and install.
# Normalize newly installed ELF to relative channel RUNPATH.
# TODO: upstream separate build/install RUNPATH support.
devkit-finalize-elf "${PREFIX}"
