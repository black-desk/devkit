#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	yazi --version | grep -F '26.9.1 (no-gitcl 2026-09-01)'
	ya --version | grep -F '26.9.1 (no-gitcl 2026-09-01)'
	ya --help
	python -I tests/terminal.py
	;;
runtime)
	unset LD_LIBRARY_PATH LD_PRELOAD
	readelf -d "${PREFIX}/bin/yazi" | grep -F "(RUNPATH)"
	ldd "${PREFIX}/bin/yazi" | grep -F "libgcc_s.so.1 =>" | grep -F "${PREFIX}/"
	readelf -d "${PREFIX}/bin/ya" | grep -F "(RUNPATH)"
	ldd "${PREFIX}/bin/ya" | grep -F "libgcc_s.so.1 =>" | grep -F "${PREFIX}/"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
