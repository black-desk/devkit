#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD
	bsdtar --version | grep -F libarchive
	bsdcpio --version
	bsdcat --version
	bsdunzip --version
	readelf -d "${PREFIX}/lib/devkit/lib/libarchive.so" | grep -F '(RUNPATH)'
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
