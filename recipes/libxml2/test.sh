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
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
