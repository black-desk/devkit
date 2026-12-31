#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD
	infocmp -A "${PREFIX}/lib/devkit/share/terminfo" xterm
	test -f "${PREFIX}/lib/devkit/share/terminfo/x/xterm"
	printf 'xterm-devkit-host|Devkit external terminal fixture,\n\tclear=\\E[H\\E[2J,\n' >host.terminfo
	tic -x -o "${PWD}/host-terminfo" host.terminfo
	test -f host-terminfo/x/xterm-devkit-host
	TERMINFO="${PWD}/host-terminfo" TERM=xterm-devkit-host clear >clear-output
	test -s clear-output
	test -f "${PREFIX}/lib/devkit/include/ncurses-${PKG_VERSION}/ncursesw/curses.h"
	test -d "$("${PREFIX}/lib/devkit/libexec/ncurses/bin/ncursesw6-config" --includedir)"
	! "${PREFIX}/lib/devkit/libexec/ncurses/bin/ncursesw6-config" --libs | grep -E "build_env|gcc-install-dir|undefined-version"
	! grep -E "build_env|gcc-install-dir|undefined-version" "${PREFIX}/lib/devkit/lib/pkgconfig/"*.pc
	for name in ncurses tinfo form menu panel ncursesw tinfow formw menuw panelw; do
		test -f "${PREFIX}/lib/devkit/lib/lib${name}.so.6"
		readelf -d "${PREFIX}/lib/devkit/lib/lib${name}.so.6" | grep -F "(RUNPATH)"
	done
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
