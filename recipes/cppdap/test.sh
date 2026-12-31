#!/usr/bin/env bash
set -ex

devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
readelf -d "${PREFIX}/lib/devkit/lib/libcppdap.so" | grep -F '(RUNPATH)'
