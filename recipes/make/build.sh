#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
./configure \
  --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/make-${LIBRARY_VERSION}" \
  --disable-dependency-tracking

# GNU Make's source tree can bootstrap itself without an existing make.
bash build.sh
# The installed make needs only glibc, so the bootstrap binary is usable as-is.
./make check
./make DESTDIR="${DEVKIT_DESTDIR}" install

# The supported includedir option already installs this package's only development
# interface, gnumake.h, at its final isolated path. No post-install moves needed.
devkit_finish_install
