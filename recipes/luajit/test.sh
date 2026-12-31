#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD LUA_PATH LUA_CPATH
	luajit -e "assert(jit.status()); require('jit.opt').start('hotloop=1'); local n=0; for i=1,10000 do n=n+i end; assert(n==50005000); assert(require('jit.util').traceinfo(1))"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
