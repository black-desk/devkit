#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath \
		--allow-unused-runpath "lib/devkit/lib/libluv.so.${PKG_VERSION}=\$ORIGIN/../.."
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD LUA_PATH LUA_CPATH
	luajit -e "local uv=require('luv'); local done=false; local t=uv.new_timer(); t:start(1,0,function() done=true; t:close() end); uv.run(); assert(done)"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
