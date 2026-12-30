#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --skip-runpath-check
	;;
runtime)
	test "$(python --version)" = "Python ${PKG_VERSION}"
	test "$(python3 --version)" = "Python ${PKG_VERSION}"
	test "$(python${PYTHON_MINOR} --version)" = "Python ${PKG_VERSION}"
	python -I tests/runtime.py
	python -I -m venv venv
	venv/bin/python -I -c 'import sys; assert sys.prefix != sys.base_prefix'
	venv/bin/python -I -m pip --version
	;;
uv-tools)
	bash tests/uv-tools.sh
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
