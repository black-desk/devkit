#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	test ! -e "${PREFIX}/include/pcre2.h"
	test ! -e "${PREFIX}/bin/pcre2-config"
	;;
features)
	bash tests/features.sh
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
