#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

install_args=(
  "PREFIX=${PREFIX}"
  "LIBDIR=${PREFIX}/lib/devkit/lib"
  "SHLIBDIR=${PREFIX}/lib/devkit/lib"
  "INCLUDEDIR=${PREFIX}/lib/devkit/include/${PKG_NAME}-${PKG_VERSION}"
  "INCDIR=${PREFIX}/lib/devkit/include/${PKG_NAME}-${PKG_VERSION}/sepol"
  "MANDIR=${PREFIX}/lib/devkit/share/man"
)
# The release's CIL lexer is generated with the build host's flex.
make -j"${CPU_COUNT}" "${install_args[@]}"
# The full suite needs CUnit and the checkpolicy source tree. Run the CIL
# regressions that the standalone libsepol release can build independently.
make -C tests test-conditional-count test-cil-empty-allowx test-cil-permissionx-range
make "${install_args[@]}" DESTDIR="${DEVKIT_DESTDIR}" install
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
