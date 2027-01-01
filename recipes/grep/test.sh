#!/usr/bin/env bash
set -euxo pipefail

devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
test "$(printf '%s\n' ab cb | "${PREFIX}/bin/grep" -P '(?<=a)b')" = ab
