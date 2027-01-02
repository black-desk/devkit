#!/usr/bin/env bash
set -euxo pipefail

devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath

printf '%s\n' before >base
printf '%s\n' after >changed
status=0
"${PREFIX}/bin/diff" -u base changed >changes || status=$?
test "${status}" = 1
grep -Fx -- '-before' changes
grep -Fx -- '+after' changes

# A relocated diff must find pr in the installed environment for -l.
status=0
PATH="${PREFIX}/bin" "${PREFIX}/bin/diff" -l base changed >paginated || status=$?
test "${status}" = 1
grep -Fx '1c1' paginated

"${PREFIX}/bin/cmp" -s base base
"${PREFIX}/bin/diff3" -m changed base base >merged
"${PREFIX}/bin/cmp" -s changed merged
"${PREFIX}/bin/sdiff" -s base base >side-by-side
test ! -s side-by-side
