#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD
	printf 'devkit lz4 roundtrip\n' >input.txt
	lz4 -f input.txt output.lz4
	lz4 -df output.lz4 output.txt
	cmp input.txt output.txt
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
