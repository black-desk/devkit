#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

./configure --prefix="${PREFIX}" --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/libgpg-error-1.51" --datarootdir="${PREFIX}/lib/devkit/share" --disable-static --disable-nls --disable-doc
make -j"${CPU_COUNT}"
# Consumers such as libassuan and GPGME locate gpgrt-config explicitly
# through their configure setup. Keep it off the user's PATH.
make DESTDIR="${DEVKIT_DESTDIR}" install bindir="${PREFIX}/lib/devkit/libexec/libgpg-error/bin"

# The private CLI links libgpg-error.
patchelf --set-rpath '$ORIGIN/../../../lib' "${DEVKIT_INSTALL_PREFIX}/lib/devkit/libexec/libgpg-error/bin/gpg-error"
devkit_finish_install
