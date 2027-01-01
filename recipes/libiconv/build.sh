#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export LDFLAGS="${LDFLAGS} -lgcc_s"
# libcharset has its own configure. Refresh both copies of GNU config so
# the top-level build and its subconfigure classify the host the same way.
for directory in build-aux libcharset/build-aux; do
  cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/config.guess" "${directory}/config.guess"
  cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/config.sub" "${directory}/config.sub"
done
./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" --enable-static --disable-rpath \
  --enable-extra-encodings
make -j"${CPU_COUNT}"
make check
# The library-only targets omit the separately licensed CLI and docs. They
# ignore DESTDIR and take their destinations directly from libdir and includedir.
install_dirs=(
  libdir="${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib"
  includedir="${DEVKIT_INSTALL_PREFIX}/lib/devkit/include/libiconv-1.18"
)
make install-lib "${install_dirs[@]}"
make -C libcharset install-lib "${install_dirs[@]}"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
