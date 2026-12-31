#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	python3 - <<'PYTHON'
import ctypes
import os

lib = ctypes.CDLL(os.environ['PREFIX'] + '/lib/devkit/lib/libtree-sitter.so')
lib.ts_parser_new.restype = ctypes.c_void_p
p = lib.ts_parser_new()
assert p
lib.ts_parser_delete.argtypes = [ctypes.c_void_p]
lib.ts_parser_delete(p)
PYTHON
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
