#!/usr/bin/env bash
set -ex

devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
test ! -e "${PREFIX}/include/zlib.h"
test ! -e "${PREFIX}/lib/libz.so"
test ! -e "${PREFIX}/lib/libz.a"
