#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
export LDFLAGS="${LDFLAGS} -Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

# Xapian uses zlib during configure. Supply the isolated headers and
# the exact channel library for the link check.
CPPFLAGS="$(pkg-config --cflags zlib)"
export CPPFLAGS
export LIBS="${PREFIX}/lib/devkit/lib/libz.so"
./configure --prefix="${PREFIX}" --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/xapian-1.4.32" --datarootdir="${PREFIX}/lib/devkit/share" --disable-static --disable-documentation
make -j"${CPU_COUNT}"
# Install xapian-config off PATH while leaving the native CLI tools public.
make install bin_SCRIPTS=
make install-binSCRIPTS bindir="${PREFIX}/lib/devkit/libexec/xapian/bin"

# Post-link exception: upstream Libtool/Waf embeds its configured installation
# directory and offers no per-target relative install RUNPATH interface.
# TODO: upstream separate build/install RUNPATH support.
devkit-finalize-elf "${PREFIX}"
