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
cd gopls
"${BUILD_PREFIX}/bin/go" mod download
"${BUILD_PREFIX}/bin/go" mod verify
# Cap Go's compiler concurrency on high-core runners. Go otherwise
# derives the package build parallelism from the available CPUs.
"${BUILD_PREFIX}/bin/go" build \
  -p 2 \
  -trimpath \
  -buildvcs=false \
  -ldflags "-s -w -X main.version=v${PKG_VERSION}" \
  -o "${DEVKIT_INSTALL_PREFIX}/bin/gopls" \
  .
devkit_finish_install
