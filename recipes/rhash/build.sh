#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export LDFLAGS="${LDFLAGS} -Wl,-rpath,${PREFIX}/lib/devkit/lib"
# The exact seed conda-forge recipe also disables the optional OpenSSL backend.
# Keep the built-in algorithms, shared/static libraries and command-line tool.
INSTALL_INCDIR="${PREFIX}/lib/devkit/include/rhash-${LIBRARY_VERSION}" \
  ./configure --prefix="${PREFIX}" --libdir="${PREFIX}/lib/devkit/lib" --mandir="${PREFIX}/lib/devkit/share/man" --localedir="${PREFIX}/lib/devkit/share/locale" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" --pkgconfigdir="${PREFIX}/lib/devkit/lib/pkgconfig" --cc="${CC}" --ar="${AR}" \
  --extra-cflags="${CFLAGS}" --extra-ldflags="${LDFLAGS} -Wl,-rpath,${SRC_DIR}/librhash" \
  --disable-openssl --enable-lib-static --enable-lib-shared
make -j"${CPU_COUNT}"
# Exercise both API linkage and the command-line checks in the source tree.
make test-libs test-full
# The default install target omits the generated library pkg-config file.
make install install-pkg-config
make -C librhash install-lib-headers install-so-link
devkit-finalize-elf "${PREFIX}"

# The shared library uses only glibc. The installed command needs RUNPATH.
patchelf --remove-rpath "$(realpath "${PREFIX}/lib/devkit/lib/librhash.so.1")"
