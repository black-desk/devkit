#!/usr/bin/env bash
set -euxo pipefail

devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
"${PREFIX}/bin/capsh" --supports=cap_chown
"${PREFIX}/bin/getpcaps" "$$"
"${PREFIX}/bin/captree" "$$"
