#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD
	test -f "${PREFIX}/lib/devkit/include/liblzma-5.8.3/lzma.h"
	test -f "${PREFIX}/lib/devkit/lib/liblzma.so"
	readelf -d "${PREFIX}/lib/devkit/lib/liblzma.so" | grep -F '(RUNPATH)'
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
