#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}"
	;;
smoke)
	test "$(command -v git)" = "${PREFIX}/bin/git"
	git --version
	git init --quiet --initial-branch=main test-repo
	test "$(git -C test-repo symbolic-ref --short HEAD)" = main
	lazygit --version >version.txt
	grep -F "commit=${LAZYGIT_COMMIT}" version.txt
	grep -F "build date=${LAZYGIT_BUILD_DATE}" version.txt
	grep -F "build source=devkit" version.txt
	grep -F "version=${PKG_VERSION}" version.txt
	grep -F "os=linux" version.txt
	grep -F "arch=amd64" version.txt
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
