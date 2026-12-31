#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
environment)
	test "$(uv --version | cut -d ' ' -f 1,2)" = "uv ${PKG_VERSION}"
	test "$(uvx --version | cut -d ' ' -f 1,2)" = "uvx ${PKG_VERSION}"
	bash tests/smoke.sh
	;;
runtime)
	unset LD_LIBRARY_PATH LD_PRELOAD
	readelf -d "${PREFIX}/bin/uv" | grep -F "(RUNPATH)"
	ldd "${PREFIX}/bin/uv" | grep -F "libgcc_s.so.1 =>" | grep -F "${PREFIX}/"
	readelf -d "${PREFIX}/bin/uvx" | grep -F "(RUNPATH)"
	ldd "${PREFIX}/bin/uvx" | grep -F "libgcc_s.so.1 =>" | grep -F "${PREFIX}/"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
