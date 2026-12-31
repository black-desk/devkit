#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD
	printf 'bootstrap bzip2 roundtrip\n' >original
	bzip2 -k original
	bzip2 -t original.bz2
	bzcat original.bz2 >restored
	cmp original restored
	bunzip2 -c original.bz2 >restored-again
	cmp original restored-again
	test ! -e "${PREFIX}/include/bzlib.h"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
