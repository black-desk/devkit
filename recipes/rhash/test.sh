#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD
	rhash --version
	printf abc >input
	rhash --sha256 --simple input | grep -F ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
	readelf -d "${PREFIX}/bin/rhash" | grep -F '(RUNPATH)'
	test ! -e "${PREFIX}/include/rhash.h"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
