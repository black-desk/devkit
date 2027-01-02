#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

export GOPATH="${SRC_DIR}/.go-path"
export GOMODCACHE="${SRC_DIR}/.go-mod-cache"
export GOCACHE="${SRC_DIR}/.go-build-cache"
export GOENV=off GOWORK=off GOTOOLCHAIN=local GOTELEMETRY=off
# The optional notmuch backend uses cgo. Give it the channel's versioned
# notmuch headers and keep it enabled for both Make and go test.
export CGO_ENABLED=1
export CGO_CFLAGS="${CFLAGS} -I${PREFIX}/lib/devkit/include/notmuch-0.39"
export CGO_LDFLAGS="${LDFLAGS}"
export GOFLAGS="-mod=readonly -tags=notmuch"
go mod download
go mod verify
# Use the pinned upstream release date for both the binary and the man pages.
# scdoc reads SOURCE_DATE_EPOCH independently of Make's DATE variable.
export SOURCE_DATE_EPOCH=1785283200 # 2026-07-29 UTC
# The recipe patch resolves these compiled-in relative paths against
# the installed executable, so filters and data follow a relocated prefix.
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
# The cgo tests for the notmuch backend load the channel's libnotmuch.so.5.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" go test ./...
make DESTDIR="${DEVKIT_DESTDIR}" install "${make_args[@]}"

devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"

# rattler-build compiles unpackaged .py files on a temporary copy with the
# current time and a random path in the bytecode. Compile the tree here with
# checked hash invalidation so packaging finds every .pyc and adds none.
"${PREFIX}/bin/devkit-normalize-python-install" \
  --python "${PREFIX}/bin/python" --installed-prefix "${PREFIX}" "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
