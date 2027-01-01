#!/usr/bin/env bash
set -euxo pipefail

devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
"${PREFIX}/bin/getenforce"
# Compile a file-context table without requiring a loaded SELinux policy.
printf '/devkit(/.*)? system_u:object_r:usr_t:s0\n' >file_contexts
"${PREFIX}/bin/sefcontext_compile" -o file_contexts.bin file_contexts
test -s file_contexts.bin
