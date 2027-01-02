#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

dependency_cflags="$("${PKG_CONFIG}" --cflags gmp libacl libattr libcap libselinux libcrypto)"
# Installed scripts use the host's /usr/bin/env.
# Clang has FLT_NORM_MAX but lacks FLT_IS_IEC_60559. Use gnulib's replacement
# float.h because its configure probe only detects the former.
CPPFLAGS="${CPPFLAGS} ${dependency_cflags}" gl_cv_header_float_h_isoc23=no \
  ./configure --prefix="${PREFIX}" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --with-libgmp --with-openssl --with-selinux \
  --enable-acl --enable-xattr --enable-libcap --enable-no-install-program=env
# The printenv tests exercise this release's env. Build it for the suite even
# though the configure option excludes it from the install targets.
make -j"${CPU_COUNT}" all src/env
# Configure can continue without the SELinux backend. Check that the built
# cp and ls actually use the file label and capability libraries.
"${READELF}" -d src/cp | grep -F '[libselinux.so.1]'
"${READELF}" -d src/ls | grep -F '[libcap.so.2]'
# The build-tree utilities need their declared channel libraries, including
# GMP, the file attribute libraries and libcrypto, before finalization.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" make -j"${CPU_COUNT}" check
# Leave the shared Info index to the installer that manages the environment.
make DESTDIR="${DEVKIT_DESTDIR}" install AM_UPDATE_INFO_DIR=no
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
