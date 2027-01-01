#!/usr/bin/env bash
set -euxo pipefail

devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath

tree="$(mktemp -d)"
trap 'rm -rf "${tree}"' EXIT
mkdir "${tree}/index"
printf '%s\n' 'devkit file' >"${tree}/index/sample with spaces.txt"
"${PREFIX}/bin/find" "${tree}/index" -type f -print0 |
  "${PREFIX}/bin/xargs" -0 -r "${PREFIX}/bin/cat" >"${tree}/contents"
test "$(cat "${tree}/contents")" = 'devkit file'

# The input is below /tmp, which upstream updatedb prunes by default.
"${PREFIX}/bin/updatedb" --localpaths="${tree}/index" \
  --prunepaths=
test "$("${PREFIX}/bin/locate" 'sample with spaces.txt')" = \
  "${tree}/index/sample with spaces.txt"
