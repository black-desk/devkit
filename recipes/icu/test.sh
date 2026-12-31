#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD ICU_DATA
	"${PREFIX}/bin/clang++" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" --unwindlib=none -O2 -fPIC -std=c++17 \
		-I"${PREFIX}/lib/devkit/include/icu-${PKG_VERSION}" \
		tests/runtime.cpp -licui18n -licuuc -licudata -lgcc_s \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o icu-runtime-probe
	./icu-runtime-probe
	icuinfo
	icu_config="${PREFIX}/lib/devkit/libexec/icu/bin/icu-config"
	test ! -e "${PREFIX}/bin/icu-config"
	test "$("${icu_config}" --prefix)" = "${PREFIX}"
	icu_cc="$("${icu_config}" --cc)"
	icu_cxx="$("${icu_config}" --cxx)"
	test "${icu_cc% }" = clang
	test "${icu_cxx% }" = clang++
	test "$("${icu_config}" --detect-prefix --prefix)" = "${PREFIX}"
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
