#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD
	msgfmt --version | grep -F '0.25.1'
	msgfmt --check -o messages.mo tests/messages.po
	msgunfmt messages.mo >restored.po
	grep -F 'bonjour' restored.po
	readelf -d "${PREFIX}/bin/msgfmt" | grep -F '(RUNPATH)'
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
