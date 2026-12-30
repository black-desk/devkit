#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}"
	;;
smoke)
	chezmoi --version | grep -F "chezmoi version v${PKG_VERSION}"
	bash tests/smoke.sh
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
