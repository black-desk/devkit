#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD
	zstd --version
	pzstd --version
	printf "bootstrap gzip compatibility\n" >input
	zstd --format=gzip input -o input.gz
	zstd -d input.gz -o restored
	cmp input restored
	readelf -d "${PREFIX}/lib/devkit/lib/libzstd.so.1" | grep -F "(RUNPATH)"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
