#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --skip-runpath-check
	;;
smoke)
	export GOENV=off
	export GOWORK=off
	export GOTOOLCHAIN=local
	export GOPATH="${PWD}/.go-path"
	export GOMODCACHE="${PWD}/.go-mod-cache"
	export GOCACHE="${PWD}/.go-build-cache"
	export GOTMPDIR="${PWD}/.go-tmp"
	mkdir -p "${GOPATH}" "${GOMODCACHE}" "${GOCACHE}" "${GOTMPDIR}"
	test -f "${PREFIX}/lib/go/${PKG_VERSION}/LICENSE"
	test -f "${PREFIX}/lib/go/${PKG_VERSION}/VERSION"
	test ! -e "${PREFIX}/LICENSE"
	test ! -e "${PREFIX}/VERSION"
	test "$(readlink "${PREFIX}/bin/go")" = "../lib/go/${PKG_VERSION}/bin/go"
	test "$(readlink "${PREFIX}/bin/gofmt")" = "../lib/go/${PKG_VERSION}/bin/gofmt"
	test "$(go version)" = "go version go${PKG_VERSION} linux/amd64"
	test "$(go env GOROOT)" = "${PREFIX}/lib/go/${PKG_VERSION}"
	CGO_ENABLED=0 go build -trimpath -buildvcs=false -o hello tests/hello.go
	test "$(./hello)" = hello-go
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
