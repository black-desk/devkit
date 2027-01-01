#!/usr/bin/env bash
set -euxo pipefail

devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
test ! -e "${PREFIX}/bin/env"
printf '%s\n' beta alpha | "${PREFIX}/bin/sort" >sorted
test "$(cat sorted)" = $'alpha\nbeta'
test "$("${PREFIX}/bin/factor" 91)" = "91: 7 13"

# Archive copies keep ACLs and user extended attributes.
"${PREFIX}/bin/setfacl" -m "u:$(id -u):r--" sorted
"${PREFIX}/bin/setfattr" -n user.devkit -v present sorted
"${PREFIX}/bin/cp" -a sorted copied
"${PREFIX}/bin/getfacl" -cn copied | grep -F "user:$(id -u):r--"
test "$("${PREFIX}/bin/getfattr" --only-values -n user.devkit copied)" = present
