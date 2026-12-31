#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD
	test -f "${PREFIX}/lib/devkit/include/libiconv-1.18/iconv.h"
	test -f "${PREFIX}/lib/devkit/lib/libiconv.so"
	test -f "${PREFIX}/lib/devkit/lib/libcharset.so"
	test ! -f "${PREFIX}/bin/iconv"
	readelf -d "${PREFIX}/lib/devkit/lib/libiconv.so" | grep -F '(RUNPATH)'
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
