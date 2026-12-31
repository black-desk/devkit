#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
search)
	test "$(rg --version | head -n 1)" = "ripgrep ${PKG_VERSION}"
	test "$(rg --no-config -N needle tests/haystack.txt)" = needle
	test "$(printf 'devkit42\n' | rg --no-config --pcre2 '(?<=devkit)[0-9]+')" = devkit42
	rg --pcre2-version
	test -s "${PREFIX}/lib/devkit/share/man/man1/rg.1"
	test -s "${PREFIX}/lib/devkit/share/bash-completion/completions/rg"
	test -s "${PREFIX}/lib/devkit/share/fish/vendor_completions.d/rg.fish"
	test -s "${PREFIX}/lib/devkit/share/zsh/site-functions/_rg"
	;;
runtime)
	unset LD_LIBRARY_PATH LD_PRELOAD
	readelf -d "${PREFIX}/bin/rg" | grep -F "(RUNPATH)"
	ldd "${PREFIX}/bin/rg" | grep -F "libgcc_s.so.1 =>" | grep -F "${PREFIX}/"
	ldd "${PREFIX}/bin/rg" | grep -F "libpcre2-8.so.0 =>" | grep -F "${PREFIX}/"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
