#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

# GMime's configure still uses the legacy GPGME helper for crypto support.
# Select the channel copy explicitly because it is installed off PATH.
export GPGME_CONFIG="${PREFIX}/lib/devkit/libexec/gpgme/bin/gpgme-config"
# Configure runs a version probe against the channel's libglib-2.0.so.0.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" ./configure --prefix="${PREFIX}" --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/gmime-3.2.7" --datarootdir="${PREFIX}/lib/devkit/share" --disable-static --disable-gtk-doc --disable-introspection --disable-vala --enable-crypto
grep -F "#define ENABLE_CRYPTO 1" config.h
make -j"${CPU_COUNT}"
make DESTDIR="${DEVKIT_DESTDIR}" install

devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
