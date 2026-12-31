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
		-I"${PREFIX}/lib/devkit/include/libarchive-${PKG_VERSION}" \
		tests/probe.c "${PREFIX}/lib/devkit/lib/libarchive.so" \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o library-probe
	./library-probe
	export PKG_CONFIG_LIBDIR="${PREFIX}/lib/devkit/lib/pkgconfig"
	unset PKG_CONFIG_PATH
	static_libs="$(pkgconf --static --libs libarchive)"
	static_libs="${static_libs/-larchive/${PREFIX}/lib/devkit/lib/libarchive.a}"
	"${PREFIX}/bin/clang" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" -O2 \
		$(pkgconf --cflags libarchive) tests/probe.c ${static_libs} \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o static-probe
	./static-probe
	if readelf -d static-probe | grep -F 'Shared library: [libarchive.so'; then exit 1; fi
	bsdtar --version | grep -F libarchive
	bsdcpio --version
	bsdcat --version
	bsdunzip --version
	readelf -d "${PREFIX}/lib/devkit/lib/libarchive.so" | grep -F '(RUNPATH)'
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
