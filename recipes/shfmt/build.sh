#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

export GOPATH="${SRC_DIR}/.go-path"
export GOMODCACHE="${SRC_DIR}/.go-mod-cache"
export GOCACHE="${SRC_DIR}/.go-build-cache"
export GOTMPDIR="${SRC_DIR}/.go-tmp"
export GOENV=off
export GOWORK=off
export GOTOOLCHAIN=local
export GOTELEMETRY=off
# Match the no-cgo baseline: this application needs no C/C++ runtime linkage.
export CGO_ENABLED=0
export GOFLAGS="-mod=readonly"

mkdir -p "${GOPATH}" "${GOMODCACHE}" "${GOCACHE}" "${GOTMPDIR}" "${DEVKIT_INSTALL_PREFIX}/bin"
test -x "${BUILD_PREFIX}/bin/go"
# Source archives have no module release metadata; stamp the pinned version
# while retaining upstream's version reporting for installed Go modules.
sed -i "s/version := \"(unknown)\"/version := \"v${PKG_VERSION}\"/" cmd/shfmt/main.go
sed -i 's/version = mod.Version/if mod.Version != "(devel)" { version = mod.Version }/' cmd/shfmt/main.go
"${BUILD_PREFIX}/bin/go" mod download
"${BUILD_PREFIX}/bin/go" mod verify
# Build both release commands with a two-job cap to bound compiler
# concurrency on high-core runners.
"${BUILD_PREFIX}/bin/go" build -p 2 -trimpath -buildvcs=false \
	-ldflags "-s -w" \
	-o "${DEVKIT_INSTALL_PREFIX}/bin/shfmt" ./cmd/shfmt
"${BUILD_PREFIX}/bin/go" build -p 2 -trimpath -buildvcs=false \
	-ldflags "-s -w" \
	-o "${DEVKIT_INSTALL_PREFIX}/bin/gosh" ./cmd/gosh
mkdir -p "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/man/man1"
# scdoc uses the epoch for the man page header. Use the upstream release date.
SOURCE_DATE_EPOCH=1788652800 \
	scdoc <cmd/shfmt/shfmt.1.scd >"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/man/man1/shfmt.1"
devkit_finish_install
