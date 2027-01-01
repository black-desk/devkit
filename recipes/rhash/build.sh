#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
# The exact seed conda-forge recipe also disables the optional OpenSSL backend.
# Keep the built-in algorithms, shared/static libraries and command-line tool.
INSTALL_INCDIR="${PREFIX}/lib/devkit/include/rhash-${LIBRARY_VERSION}" \
  ./configure --prefix="${PREFIX}" --libdir="${PREFIX}/lib/devkit/lib" --mandir="${PREFIX}/lib/devkit/share/man" --localedir="${PREFIX}/lib/devkit/share/locale" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" --pkgconfigdir="${PREFIX}/lib/devkit/lib/pkgconfig" --cc="${CC}" --ar="${AR}" \
  --extra-cflags="${CFLAGS}" --extra-ldflags="${LDFLAGS}" \
  --disable-openssl --enable-lib-static --enable-lib-shared
make -j"${CPU_COUNT}"
# Exercise both API linkage and the command-line checks in the source tree.
make test-libs test-full
# The default install target omits the generated library pkg-config file.
make DESTDIR="${DEVKIT_DESTDIR}" install install-pkg-config
make -C librhash DESTDIR="${DEVKIT_DESTDIR}" install-lib-headers install-so-link
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
