#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	bash tests/discovery.sh
	test "$(readlink "${PREFIX}/bin/pkg-config")" = pkgconf
	version_output="$(${PREFIX}/bin/pkgconf --version)"
	test "${version_output}" = "${PKG_VERSION}"
	compatibility_output="$(${PREFIX}/bin/pkg-config --version)"
	test "${compatibility_output}" = "${PKG_VERSION}"
	printf '%s\n' "prefix=${PREFIX}" 'Name: devkit-smoke' \
		'Description: pkgconf smoke metadata' 'Version: 1.2.3' \
		"Cflags: -I${PREFIX}/include/devkit-smoke" \
		"Libs: ${PREFIX}/lib/devkit/lib/libdevkit-smoke.so" > \
		"${PWD}/devkit-smoke.pc"
	export PKG_CONFIG_PATH="${PWD}"
	modversion_output="$(${PREFIX}/bin/pkg-config --modversion devkit-smoke)"
	test "${modversion_output}" = "1.2.3"
	cflags_output="$(${PREFIX}/bin/pkg-config --cflags devkit-smoke)"
	test "${cflags_output}" = "-I${PREFIX}/include/devkit-smoke"
	libs_output="$(${PREFIX}/bin/pkg-config --libs devkit-smoke)"
	test "${libs_output}" = "${PREFIX}/lib/devkit/lib/libdevkit-smoke.so"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
