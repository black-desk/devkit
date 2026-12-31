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
		-I"${PREFIX}/lib/devkit/include/libnghttp2-${PKG_VERSION}" \
		tests/probe.c "${PREFIX}/lib/devkit/lib/libnghttp2.so" \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o library-probe
	./library-probe
	nghttp --version
	nghttpd --version
	nghttpx --version
	h2load --version
	readelf -d "${PREFIX}/lib/devkit/lib/libnghttp2.so" | grep -F '(RUNPATH)'
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
