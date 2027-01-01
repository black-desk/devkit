#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

export GOPATH="${SRC_DIR}/.go-path"
export GOMODCACHE="${SRC_DIR}/.go-mod-cache"
export GOCACHE="${SRC_DIR}/.go-build-cache"
export GOTMPDIR="${SRC_DIR}/.go-tmp"
export GOENV=off GOWORK=off GOTOOLCHAIN=local GOTELEMETRY=off
# Keep the CLI's Go build independent of the build host's C libraries.
export CGO_ENABLED=0
export GOFLAGS="-mod=readonly"

mkdir -p "${GOPATH}" "${GOMODCACHE}" "${GOCACHE}" "${GOTMPDIR}" \
	"${DEVKIT_INSTALL_PREFIX}/bin" \
	"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/bash-completion/completions" \
	"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/fish/vendor_completions.d" \
	"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/zsh/site-functions"

go mod download
go mod verify
# Stamp the archive's release version and identify the packager in version output.
go build -trimpath -buildvcs=false \
	-ldflags "-s -w -X main.version=${PKG_VERSION} -X main.builtBy=devkit" \
	-o "${DEVKIT_INSTALL_PREFIX}/bin/chezmoi" .
"${DEVKIT_INSTALL_PREFIX}/bin/chezmoi" completion bash >"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/bash-completion/completions/chezmoi"
"${DEVKIT_INSTALL_PREFIX}/bin/chezmoi" completion fish >"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/fish/vendor_completions.d/chezmoi.fish"
"${DEVKIT_INSTALL_PREFIX}/bin/chezmoi" completion zsh >"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/zsh/site-functions/_chezmoi"
devkit_finish_install
