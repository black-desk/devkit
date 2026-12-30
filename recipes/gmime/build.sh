#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
export LDFLAGS="${LDFLAGS} -Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

# GMime's configure still uses the legacy GPGME helper for crypto support.
# Select the channel copy explicitly because it is installed off PATH.
export GPGME_CONFIG="${PREFIX}/lib/devkit/libexec/gpgme/bin/gpgme-config"
./configure --prefix="${PREFIX}" --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/gmime-3.2.7" --datarootdir="${PREFIX}/lib/devkit/share" --disable-static --disable-gtk-doc --disable-introspection --disable-vala --enable-crypto
grep -F "#define ENABLE_CRYPTO 1" config.h
make -j"${CPU_COUNT}"
make install

# Post-link exception: upstream Libtool/Waf embeds its configured installation
# directory and offers no per-target relative install RUNPATH interface.
# TODO: upstream separate build/install RUNPATH support.
devkit-finalize-elf "${PREFIX}"
