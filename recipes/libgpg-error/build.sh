#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
export LDFLAGS="${LDFLAGS} -Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

./configure --prefix="${PREFIX}" --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/libgpg-error-1.51" --datarootdir="${PREFIX}/lib/devkit/share" --disable-static --disable-nls --disable-doc
make -j"${CPU_COUNT}"
# Consumers such as libassuan and GPGME locate gpgrt-config explicitly
# through their configure setup. Keep it off the user's PATH.
make install bindir="${PREFIX}/lib/devkit/libexec/libgpg-error/bin"

# The library itself uses only glibc. The private CLI links libgpg-error.
patchelf --remove-rpath "$(realpath "${PREFIX}/lib/devkit/lib/libgpg-error.so.0")"
patchelf --set-rpath '$ORIGIN/../../../lib' "${PREFIX}/lib/devkit/libexec/libgpg-error/bin/gpg-error"
