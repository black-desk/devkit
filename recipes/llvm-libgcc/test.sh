#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}"
	;;
smoke)
	# Let runtime-probe load the unwinder explicitly. Its RUNPATH lets
	# the second invocation find the libunwind alias by name.
	"${PREFIX}/bin/clang" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" \
		--unwindlib=none -O2 \
		-isystem "${PREFIX}/lib/devkit/include/libunwind-${PKG_VERSION}" \
		tests/runtime.c -ldl "-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" \
		-o runtime-probe
	readelf -d "${PREFIX}/lib/devkit/lib/libgcc_s.so.1" | grep -F '(RUNPATH)'
	# Each invocation starts with a fresh dynamic-loader state.
	./runtime-probe "${PREFIX}/lib/devkit/lib/libgcc_s.so.1"
	./runtime-probe libunwind.so.1
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
