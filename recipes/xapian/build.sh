#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

# Xapian uses zlib during configure. Supply the isolated headers and
# the exact channel library for the link check.
CPPFLAGS="$(pkg-config --cflags zlib)"
export CPPFLAGS
export LIBS="${PREFIX}/lib/devkit/lib/libz.so"
# Configure runs C++ and zlib probes against the channel's libc++ and libz.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" ./configure --prefix="${PREFIX}" --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/xapian-1.4.32" --datarootdir="${PREFIX}/lib/devkit/share" --disable-static --disable-documentation
make -j"${CPU_COUNT}"
# Install xapian-config off PATH while leaving the native CLI tools public.
make DESTDIR="${DEVKIT_DESTDIR}" install bin_SCRIPTS=
make DESTDIR="${DEVKIT_DESTDIR}" install-binSCRIPTS bindir="${PREFIX}/lib/devkit/libexec/xapian/bin"

devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
