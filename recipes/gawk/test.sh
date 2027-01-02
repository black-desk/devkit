#!/usr/bin/env bash
set -euxo pipefail

devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
test "$(printf '%s\n' 'hello 42' | "${PREFIX}/bin/awk" '{ print $2 }')" = 42
test "$("${PREFIX}/bin/gawk" -M 'BEGIN { print 9007199254740992 + 1 }')" = 9007199254740993

# Load an installed extension through gawk's default relocated search path.
unset AWKLIBPATH
"${PREFIX}/bin/gawk" -M '@load "filefuncs"
  @load "intdiv"
  BEGIN { if (stat(".", info) != 0) exit 1 }
'
