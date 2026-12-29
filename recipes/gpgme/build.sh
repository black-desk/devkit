#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export PATH="${BUILD_PREFIX}/bin:${PATH}"
export CFLAGS="${DEVKIT_CLANG_FLAGS} -O2 -fPIC"
export CXXFLAGS="${CFLAGS}"
export CPPFLAGS=""
export LDFLAGS="${DEVKIT_CLANG_FLAGS} -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib -Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib"
export PKG_CONFIG="${BUILD_PREFIX}/bin/pkg-config"
export PKG_CONFIG_LIBDIR="${PREFIX}/lib/devkit/lib/pkgconfig"
export PKG_CONFIG_PATH="${PKG_CONFIG_LIBDIR}"

export GPGRT_CONFIG="${PREFIX}/lib/devkit/libexec/libgpg-error/bin/gpgrt-config --libdir=${PREFIX}/lib/devkit/lib"
./configure --prefix="${PREFIX}" --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/gpgme-1.24.2" --datarootdir="${PREFIX}/lib/devkit/share" --disable-static --enable-languages=cl --disable-gpg-test --disable-gpgsm-test --disable-gpgconf-test --disable-g13-test
make -j"${CPU_COUNT}"
make install bindir="${PREFIX}/lib/devkit/libexec/gpgme/bin"
# New GPGME defaults to gpgrt-config; GMime 3.2 still uses this generated
# compatibility helper. Install it through its upstream target off PATH.
make -C src install-binSCRIPTS bin_SCRIPTS=gpgme-config \
  bindir="${PREFIX}/lib/devkit/libexec/gpgme/bin"

# Post-link exception: upstream Libtool/Waf embeds its configured installation
# directory and offers no per-target relative install RUNPATH interface.
# TODO: upstream separate build/install RUNPATH support.
devkit-finalize-elf "${PREFIX}"
