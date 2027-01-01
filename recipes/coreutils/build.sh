#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

gmp_cflags="$("${PKG_CONFIG}" --cflags gmp)"
# Use packaged GMP for factor. Keep the built-in checksum implementation
# and disable the optional ACL, xattr, SELinux and capability backends.
# Installed scripts use the host's /usr/bin/env.
# Clang has FLT_NORM_MAX but lacks FLT_IS_IEC_60559. Use gnulib's replacement
# float.h because its configure probe only detects the former.
CPPFLAGS="${CPPFLAGS} ${gmp_cflags}" gl_cv_header_float_h_isoc23=no \
  ./configure --prefix="${PREFIX}" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --with-libgmp --without-openssl --without-selinux \
  --disable-acl --disable-xattr --disable-libcap --enable-no-install-program=env
# The printenv tests exercise this release's env. Build it for the suite even
# though the configure option excludes it from the install targets.
make -j"${CPU_COUNT}" all src/env
# The build-tree factor executable needs the channel's GMP.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" make -j"${CPU_COUNT}" check
# Leave the shared Info index to the installer that manages the environment.
make install AM_UPDATE_INFO_DIR=no
devkit-finalize-elf "${PREFIX}"
