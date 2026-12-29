#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export PATH="${BUILD_PREFIX}/bin:${PATH}"
export CPPFLAGS=""
export LDFLAGS="${LDFLAGS} -Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib"
export PKG_CONFIG="${BUILD_PREFIX}/bin/pkg-config"
export PKG_CONFIG_LIBDIR="${PREFIX}/lib/devkit/lib/pkgconfig"
export PKG_CONFIG_PATH="${PKG_CONFIG_LIBDIR}"

CPPFLAGS="$(pkg-config --cflags zlib)"
export CPPFLAGS
export LIBS="${PREFIX}/lib/devkit/lib/libz.so"
./configure --prefix="${PREFIX}" --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/xapian-1.4.32" --datarootdir="${PREFIX}/lib/devkit/share" --disable-static --disable-documentation
make -j"${CPU_COUNT}"
make install bin_SCRIPTS=
make install-binSCRIPTS bindir="${PREFIX}/lib/devkit/libexec/xapian/bin"

# Post-link exception: upstream Libtool/Waf embeds its configured installation
# directory and offers no per-target relative install RUNPATH interface.
# TODO: upstream separate build/install RUNPATH support.
devkit-finalize-elf "${PREFIX}"
