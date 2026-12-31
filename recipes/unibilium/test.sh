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

lib = ctypes.CDLL(os.environ['PREFIX'] + '/lib/devkit/lib/libunibilium.so')
lib.unibi_dummy.restype = ctypes.c_void_p
p = lib.unibi_dummy()
assert p
lib.unibi_destroy.argtypes = [ctypes.c_void_p]
lib.unibi_destroy(p)
PYTHON
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
