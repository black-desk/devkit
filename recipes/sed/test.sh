#!/usr/bin/env bash
set -euxo pipefail

devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
printf 'answer=41\n' >input
"${PREFIX}/bin/sed" -i 's/41/42/' input
test "$(cat input)" = 'answer=42'
