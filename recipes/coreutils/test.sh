#!/usr/bin/env bash
set -euxo pipefail

devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
test ! -e "${PREFIX}/bin/env"
printf '%s\n' beta alpha | "${PREFIX}/bin/sort" >sorted
test "$(cat sorted)" = $'alpha\nbeta'
test "$("${PREFIX}/bin/factor" 91)" = "91: 7 13"
