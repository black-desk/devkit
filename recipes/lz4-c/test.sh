#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}"
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD
	"${PREFIX}/bin/clang" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" -O2 -fPIC \
		-I"${PREFIX}/lib/devkit/include/lz4-${PKG_VERSION}" \
		tests/probe.c "${PREFIX}/lib/devkit/lib/liblz4.so" \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o library-probe
	./library-probe
	printf 'devkit lz4 roundtrip\n' >input.txt
	lz4 -f input.txt output.lz4
	lz4 -df output.lz4 output.txt
	cmp input.txt output.txt
	readelf -d "${PREFIX}/lib/devkit/lib/liblz4.so" | grep -F '(RUNPATH)'
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
