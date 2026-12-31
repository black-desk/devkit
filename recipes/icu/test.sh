#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD ICU_DATA
	icuinfo
	test ! -e "${PREFIX}/bin/icu-config"
	test -f "${PREFIX}/lib/devkit/lib/icu/${PKG_VERSION}/pkgdata.inc"
	! grep -E "build_env|host_env|gcc-install-dir|--config=|rattler-build" "${PREFIX}/lib/devkit/lib/icu/${PKG_VERSION}/pkgdata.inc"
	test -f "${PREFIX}/lib/devkit/include/icu-${PKG_VERSION}/unicode/ucnv.h"
	for library in icudata icuuc icui18n icuio icutu; do readelf -d "${PREFIX}/lib/devkit/lib/lib${library}.so" | grep -F '(RUNPATH)'; done
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
