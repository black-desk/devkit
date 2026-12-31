#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
diff)
	difft --version >version.txt
	test "$(head -n 1 version.txt)" = "Difftastic ${PKG_VERSION}"
	grep -Fx "Toolchain: 1.98.1" version.txt
	difft --color never --syntax-highlight off tests/old.rs tests/new.rs >diff.txt
	grep -F 'foo()' diff.txt
	grep -F 'bar()' diff.txt
	test -s "${PREFIX}/lib/devkit/share/man/man1/difft.1"
	;;
runtime)
	unset LD_LIBRARY_PATH LD_PRELOAD
	readelf -d "${PREFIX}/bin/difft" | grep -F "(RUNPATH)"
	ldd "${PREFIX}/bin/difft" | grep -F "libgcc_s.so.1 =>" | grep -F "${PREFIX}/"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
