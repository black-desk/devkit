#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD
	xmllint --version 2>&1 | tee features.txt
	grep -F ICU features.txt
	grep -F Zlib features.txt
	grep -F Schematron features.txt
	printf '<root>bootstrap</root>\n' >input.xml
	test "$(xmllint --xpath 'string(/root)' input.xml)" = bootstrap
	test -f "${PREFIX}/lib/devkit/include/libxml2-${PKG_VERSION}/libxml2/libxml/parser.h"
	readelf -d "${PREFIX}/lib/devkit/lib/libxml2.so" | grep -F '(RUNPATH)'
	readelf -d "${PREFIX}/lib/devkit/lib/libxml2.so.16" | grep -F 'Shared library: [libz.so.1]'
	"${PREFIX}/bin/clang" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" -O2 -fPIC \
		-I"${PREFIX}/lib/devkit/include/libxml2-${PKG_VERSION}/libxml2" \
		tests/probe.c "${PREFIX}/lib/devkit/lib/libxml2.so" \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o library-probe
	./library-probe
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
