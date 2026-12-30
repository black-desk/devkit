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

# Post-link exception: upstream Libtool/Waf embeds its configured installation
# directory and offers no per-target relative install RUNPATH interface.
# TODO: upstream separate build/install RUNPATH support.
devkit-finalize-elf "${PREFIX}"
