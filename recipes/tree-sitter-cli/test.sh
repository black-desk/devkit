#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
parser)
	test "$(tree-sitter --version | cut -d ' ' -f 1,2)" = "tree-sitter ${PKG_VERSION}"
	bash tests/smoke.sh
	;;
runtime)
	unset LD_LIBRARY_PATH LD_PRELOAD
	readelf -d "${PREFIX}/bin/tree-sitter" | grep -F '(RUNPATH)'
	ldd "${PREFIX}/bin/tree-sitter" | grep -F 'libgcc_s.so.1 =>' | grep -F "${PREFIX}/"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
