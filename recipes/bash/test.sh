#!/usr/bin/env bash
set -euxo pipefail

devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
"${PREFIX}/bin/bash" --noprofile --norc -c '
  declare -A items=([devkit]=ok)
  [[ ${items[devkit]} == ok ]] || exit 1
  set -o emacs
  bind -q self-insert
'
