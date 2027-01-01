#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${PKGCONF_VERSION:?rattler-build must provide PKGCONF_VERSION}"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"

# Default metadata lookup is host-only; recipes opt in with PKG_CONFIG_LIBDIR.
# Upstream defaults to {prefix}/{libdir}/pkgconfig:{prefix}/{datadir}/pkgconfig;
# with our --prefix that would search the channel. Override it with host paths,
# covering Debian multiarch and lib64 layouts on supported x86_64 Linux hosts.
# Do not derive this list from the build machine.
# with-system-libdir/includedir below filter redundant -L/-I output; they do
# not add metadata search paths. Leave /usr/local paths out of those filters:
# its library directories are not necessarily host linker defaults, and even
# /usr/local/include depends on the host compiler configuration. Preserve the
# explicit flags from .pc files rather than assume those paths are implicit.
meson setup build \
  --buildtype=release \
  --default-library=static \
  --prefix="${PREFIX}" \
  --libdir=lib/devkit/lib \
  --includedir=lib/devkit/include --datadir=lib/devkit/share \
  --libexecdir=lib/devkit/libexec \
  --wrap-mode=nofallback \
  -Dwith-pkg-config-dir=/usr/local/lib/x86_64-linux-gnu/pkgconfig:/usr/local/lib64/pkgconfig:/usr/local/lib/pkgconfig:/usr/local/share/pkgconfig:/usr/lib/x86_64-linux-gnu/pkgconfig:/usr/lib64/pkgconfig:/usr/lib/pkgconfig:/usr/share/pkgconfig \
  -Dwith-system-libdir=/usr/lib/x86_64-linux-gnu:/usr/lib:/usr/lib64 \
  -Dwith-system-includedir=/usr/include

meson compile -C build
meson test -C build --print-errorlogs

# This package intentionally exposes the command-line interface only. Keeping
# libpkgconf private avoids publishing another ordinary C library interface.
install -d -m 0755 "${DEVKIT_INSTALL_PREFIX}/bin"
install -m 0755 build/pkgconf "${DEVKIT_INSTALL_PREFIX}/bin/pkgconf"
ln -s pkgconf "${DEVKIT_INSTALL_PREFIX}/bin/pkg-config"
install -d -m 0755 "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/devkit"
install -m 0644 "${SRC_DIR}/pkg-config-env.sh" "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
