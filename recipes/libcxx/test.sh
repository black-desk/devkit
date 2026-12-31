#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	# Link the three channel runtime libraries explicitly and give the
	# probe a RUNPATH into the installed test environment.
	"${PREFIX}/bin/clang++" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" \
		--unwindlib=none -O2 -std=c++20 -nostdlib++ \
		tests/runtime.cpp -lc++ -lc++abi -lgcc_s -ldl -pthread \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" \
		-o libcxx-probe
	readelf -d "${PREFIX}/lib/devkit/lib/libc++.so.1" | grep -F '(RUNPATH)'
	readelf -d "${PREFIX}/lib/devkit/lib/libc++abi.so.1" | grep -F '(RUNPATH)'
	./libcxx-probe "${PREFIX}"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
