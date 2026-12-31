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
		-I"${PREFIX}/lib/devkit/include/krb5-${PKG_VERSION}" \
		tests/probe.c "${PREFIX}/lib/devkit/lib/libkrb5.so" \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o library-probe
	./library-probe
	"${PREFIX}/lib/devkit/libexec/krb5/bin/krb5-config" --version | grep -F "1.22.2"
	readelf -d "${PREFIX}/lib/devkit/lib/libkrb5.so" | grep -F '(RUNPATH)'
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
