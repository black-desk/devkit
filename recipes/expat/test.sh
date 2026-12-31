#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD
	xmlwf -v | grep -F expat_2.8.5
	printf '<devkit/>\n' >valid.xml
	xmlwf valid.xml
	printf '<devkit>\n' >invalid.xml
	if xmlwf invalid.xml; then exit 1; fi
	readelf -d "${PREFIX}/bin/xmlwf" | grep -F '(RUNPATH)'
	test ! -e "${PREFIX}/include/expat.h"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
