#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	python3 -c "import ctypes, os; lib=ctypes.CDLL(os.environ['PREFIX']+'/lib/devkit/lib/libutf8proc.so'); lib.utf8proc_version.restype=ctypes.c_char_p; assert(lib.utf8proc_version()==b'2.11.3')"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
