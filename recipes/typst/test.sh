#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
compile)
	typst --version | grep -F "typst ${PKG_VERSION}"
	bash tests/smoke.sh
	;;
runtime)
	unset LD_LIBRARY_PATH LD_PRELOAD
	readelf -d "${PREFIX}/bin/typst" | grep -F '(RUNPATH)'
	ldd "${PREFIX}/bin/typst" | grep -F 'libgcc_s.so.1 =>' | grep -F "${PREFIX}/"
	ldd "${PREFIX}/bin/typst" | grep -F 'libssl.so.3 =>' | grep -F "${PREFIX}/"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
