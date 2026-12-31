#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
find)
	test "$(fd --version)" = "fd ${PKG_VERSION}"
	test "$(fd -1 needle tests)" = "tests/needle.txt"
	test -s "${PREFIX}/lib/devkit/share/man/man1/fd.1"
	test -s "${PREFIX}/lib/devkit/share/bash-completion/completions/fd"
	test -s "${PREFIX}/lib/devkit/share/fish/vendor_completions.d/fd.fish"
	test -s "${PREFIX}/lib/devkit/share/zsh/site-functions/_fd"
	;;
runtime)
	unset LD_LIBRARY_PATH LD_PRELOAD
	readelf -d "${PREFIX}/bin/fd" | grep -F "(RUNPATH)"
	ldd "${PREFIX}/bin/fd" | grep -F "libgcc_s.so.1 =>" | grep -F "${PREFIX}/"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
