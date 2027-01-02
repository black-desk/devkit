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
	"${DEVKIT_INSTALL_PREFIX}/bin" "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/man/man1" \
	"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/bash-completion/completions" \
	"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/fish/vendor_completions.d" \
	"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/zsh/site-functions"

go mod download
go mod verify
# Stamp the archive's release version without reading devkit Git metadata.
go build -trimpath -buildvcs=false \
	-ldflags "-s -w -X github.com/cli/cli/v2/internal/build.Version=${PKG_VERSION}" \
	-o "${DEVKIT_INSTALL_PREFIX}/bin/gh" ./cmd/gh
# gen-docs formats the epoch in the local time zone. Use the release date in UTC.
SOURCE_DATE_EPOCH=1792454400 TZ=UTC \
	go run ./cmd/gen-docs --man-page --doc-path "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/man/man1/"
"${DEVKIT_INSTALL_PREFIX}/bin/gh" completion --shell bash >"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/bash-completion/completions/gh"
"${DEVKIT_INSTALL_PREFIX}/bin/gh" completion --shell fish >"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/fish/vendor_completions.d/gh.fish"
"${DEVKIT_INSTALL_PREFIX}/bin/gh" completion --shell zsh >"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/zsh/site-functions/_gh"
devkit_finish_install
