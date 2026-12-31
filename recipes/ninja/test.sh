#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD
	test "$(ninja --version)" = "${PKG_VERSION}"
	readelf -d "${PREFIX}/bin/ninja" | grep -F '(RUNPATH)'
	ninja -f tests/build.ninja
	cmp tests/input.txt copied.txt
	ninja -f tests/build.ninja | grep -F 'no work to do'
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
