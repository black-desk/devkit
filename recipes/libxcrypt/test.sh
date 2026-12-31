#!/usr/bin/env bash
set -ex

devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
test ! -e "${PREFIX}/lib/libcrypt.so.1"
