#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}"
	;;
smoke)
	"${PREFIX}/bin/clang" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" -O2 \
		-I"${PREFIX}/lib/devkit/include/libuv-${PKG_VERSION}" \
		tests/probe.c "${PREFIX}/lib/devkit/lib/libuv.so" \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o uv-probe
	./uv-probe "${PKG_VERSION}"
	readelf -d "${PREFIX}/lib/devkit/lib/libuv.so.1" | grep -F '(RUNPATH)'
	test ! -e "${PREFIX}/include/uv.h"
	export PKG_CONFIG_LIBDIR="${PREFIX}/lib/devkit/lib/pkgconfig"
	unset PKG_CONFIG_PATH
	pkg-config --cflags libuv | grep -F "/include/libuv-${PKG_VERSION}"
	pkg-config --libs libuv | grep -F -- '-luv'
	static_libs="$(pkg-config --libs libuv-static)"
	for library in pthread dl rt m; do
		printf '%s\n' "$static_libs" | grep -F -- "-l${library}"
	done
	"${PREFIX}/bin/clang" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" -O2 \
		$(pkg-config --cflags libuv-static) tests/probe.c \
		${static_libs} \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o uv-static-probe
	./uv-static-probe "${PKG_VERSION}"
	if readelf -d uv-static-probe | grep -F 'Shared library: [libuv.so'; then
		exit 1
	fi
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
