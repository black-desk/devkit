#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD
	"${PREFIX}/bin/clang" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" -O2 -fPIC \
		-I"${PREFIX}/lib/devkit/include/expat-${PKG_VERSION}" \
		tests/probe.c "${PREFIX}/lib/devkit/lib/libexpat.so" \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o library-probe
	./library-probe | grep -Fx devkit
	xmlwf -v | grep -F expat_2.8.5
	printf '<devkit/>\n' >valid.xml
	xmlwf valid.xml
	printf '<devkit>\n' >invalid.xml
	if xmlwf invalid.xml; then exit 1; fi
	readelf -d "${PREFIX}/bin/xmlwf" | grep -F '(RUNPATH)'
	export PKG_CONFIG_LIBDIR="${PREFIX}/lib/devkit/lib/pkgconfig"
	unset PKG_CONFIG_PATH
	test "$(command -v pkg-config)" = "${PREFIX}/bin/pkg-config"
	pc_path="$("${PREFIX}/bin/pkg-config" --path expat)"
	cflags="$("${PREFIX}/bin/pkg-config" --cflags expat)"
	cflags="${cflags% }"
	test "$cflags" = "-I${PREFIX}/lib/devkit/include/expat-${PKG_VERSION}"
	libs="$("${PREFIX}/bin/pkg-config" --libs expat)"
	libs="${libs% }"
	test "$libs" = "-L${PREFIX}/lib/devkit/lib -lexpat"
	test "$("${PREFIX}/bin/pkg-config" --modversion expat)" = "${PKG_VERSION}"
	test ! -e "${PREFIX}/include/expat.h"
	cmake -S tests -B consumer-build \
		-DCMAKE_PREFIX_PATH="${PREFIX}/lib/devkit" \
		-DCMAKE_C_COMPILER="${PREFIX}/bin/clang" \
		-DCMAKE_C_FLAGS="--no-default-config --config=${PREFIX}/lib/devkit/share/devkit/clang.cfg" \
		-DCMAKE_BUILD_RPATH="${PREFIX}/lib/devkit/lib"
	cmake --build consumer-build
	./consumer-build/expat-consumer | grep -Fx devkit
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
