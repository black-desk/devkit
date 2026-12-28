#!/usr/bin/env bash
set -euxo pipefail

export PATH="${BUILD_PREFIX}/bin:${PATH}"
export CC="${BUILD_PREFIX}/bin/clang"
export CXX="${BUILD_PREFIX}/bin/clang++"
export AR="${BUILD_PREFIX}/bin/llvm-ar"
export RANLIB="${BUILD_PREFIX}/bin/llvm-ranlib"
export NM="${BUILD_PREFIX}/bin/llvm-nm"
export STRIP="${BUILD_PREFIX}/bin/llvm-strip"
export CFLAGS="--no-default-config --config=${BUILD_PREFIX}/lib/devkit/share/devkit/clang.cfg -O2 -fPIC"
export CXXFLAGS="${CFLAGS}"
export CPPFLAGS=""
export LDFLAGS="--no-default-config --config=${BUILD_PREFIX}/lib/devkit/share/devkit/clang.cfg -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib -Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib"
export PKG_CONFIG="${BUILD_PREFIX}/bin/pkg-config"
export PKG_CONFIG_LIBDIR="${PREFIX}/lib/devkit/lib/pkgconfig"
export PKG_CONFIG_PATH="${PKG_CONFIG_LIBDIR}"

export GOPATH="${SRC_DIR}/.go-path"
export GOMODCACHE="${SRC_DIR}/.go-mod-cache"
export GOCACHE="${SRC_DIR}/.go-build-cache"
export GOENV=off GOWORK=off GOTOOLCHAIN=local GOTELEMETRY=off
export CGO_ENABLED=1
export CGO_CFLAGS="${CFLAGS} -I${PREFIX}/lib/devkit/include/notmuch-0.39"
export CGO_LDFLAGS="${LDFLAGS}"
export GOFLAGS="-mod=readonly -tags=notmuch"
go mod download
go mod verify
# Use the pinned upstream release date for both the binary and the man pages.
# scdoc reads SOURCE_DATE_EPOCH independently of Make's DATE variable.
export SOURCE_DATE_EPOCH=1785283200 # 2026-07-29 UTC
make_args=(
  VERSION="${PKG_VERSION}" DATE=2026-07-29
  PREFIX="${PREFIX}" SHAREDIR="${PREFIX}/lib/devkit/share/aerc"
  LIBEXECDIR="${PREFIX}/lib/devkit/libexec/aerc"
  MANDIR="${PREFIX}/lib/devkit/share/man"
  ICONDIR="${PREFIX}/lib/devkit/share/icons/hicolor/scalable/apps"
  DESKTOPDIR="${PREFIX}/lib/devkit/share/applications"
  GO_EXTRA_LDFLAGS="-X git.sr.ht/~rjarry/aerc/config.shareDir=lib/devkit/share/aerc -X git.sr.ht/~rjarry/aerc/config.libexecDir=lib/devkit/libexec/aerc"
)
make -j"${CPU_COUNT}" "${make_args[@]}"
go test ./...
make install "${make_args[@]}"

# Post-link exception: Go/cgo and filter Make rules use build-time linker flags.
# Normalize newly installed ELF to relative channel RUNPATH.
# TODO: upstream separate build/install RUNPATH support.
devkit-finalize-elf "${PREFIX}"

# rattler-build compiles unpackaged .py files on a temporary copy with the
# current time and a random path in the bytecode. Compile the tree here with
# checked hash invalidation so packaging finds every .pyc and adds none.
"${PREFIX}/bin/devkit-normalize-python-install" \
  --python "${PREFIX}/bin/python" "${PREFIX}"
