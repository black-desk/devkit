#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD
	"${PREFIX}/bin/clang++" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" --unwindlib=none -O2 -fPIC \
		-I"${PREFIX}/lib/devkit/include/jsoncpp-${PKG_VERSION}" \
		tests/probe.cpp "${PREFIX}/lib/devkit/lib/libjsoncpp.so" -pthread -lgcc_s \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o library-probe
	./library-probe
	readelf -d "${PREFIX}/lib/devkit/lib/libjsoncpp.so" | grep -F '(RUNPATH)'
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
