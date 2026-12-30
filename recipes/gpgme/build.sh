#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
export LDFLAGS="${LDFLAGS} -Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

# The bundled Autoconf macro expects a bare executable path and looks for
# lib/pkgconfig relative to its bin directory. Give it that layout in the work tree.
gpgrt_prefix="${PWD}/gpgrt-tools"
install -d -m 0755 "${gpgrt_prefix}/bin"
ln -s "${PREFIX}/lib/devkit/libexec/libgpg-error/bin/gpgrt-config" "${gpgrt_prefix}/bin/gpgrt-config"
ln -s "${PREFIX}/lib/devkit/lib" "${gpgrt_prefix}/lib"
export GPGRT_CONFIG="${gpgrt_prefix}/bin/gpgrt-config"
# Build the C binding and disable integration tests that invoke GnuPG
# programs such as gpg and gpgsm, which are outside this build environment.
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
