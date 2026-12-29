#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

# The closure builds skip the upstream suites; standalone builds run them by default.
case "${DEVKIT_RUN_TESTS:-1}" in
  0 | 1) ;;
  *)
    printf 'error: DEVKIT_RUN_TESTS must be 0 or 1\n' >&2
    exit 1
    ;;
esac
: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export PATH="${BUILD_PREFIX}/bin:${PATH}"
export CFLAGS="${DEVKIT_CLANG_FLAGS} -O2 -fPIC"
# clang.cfg already selects libc++ headers. Adding a second copy from the
# native host prefix breaks C wrapper include_next. Both prefixes select
# the same libc++ package from the completed input generation.
export CXXFLAGS="${CFLAGS}"
export CPPFLAGS="${DEVKIT_CLANG_FLAGS}"
export LDFLAGS="${DEVKIT_CLANG_FLAGS} -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib -Wl,-rpath,${PREFIX}/lib/devkit/lib"
# The exact seed conda-forge recipe also disables the optional OpenSSL backend.
# Keep the built-in algorithms, shared/static libraries and command-line tool.
INSTALL_INCDIR="${PREFIX}/lib/devkit/include/rhash-${LIBRARY_VERSION}" \
  ./configure --prefix="${PREFIX}" --libdir="${PREFIX}/lib/devkit/lib" --mandir="${PREFIX}/lib/devkit/share/man" --localedir="${PREFIX}/lib/devkit/share/locale" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" --pkgconfigdir="${PREFIX}/lib/devkit/lib/pkgconfig" --cc="${CC}" --ar="${AR}" \
  --extra-cflags="${CFLAGS}" --extra-ldflags="${LDFLAGS} -Wl,-rpath,${SRC_DIR}/librhash" \
  --disable-openssl --enable-lib-static --enable-lib-shared
make -j"${CPU_COUNT}"
if [[ "${DEVKIT_RUN_TESTS:-1}" == 1 ]]; then
  make test-libs test-full
fi
# The default install target omits the generated library pkg-config file.
make install install-pkg-config
make -C librhash install-lib-headers install-so-link
# Post-link exception: Upstream configuration uses common link flags for build-tree librhash and installed library/tool.
# TODO: replace with target-specific upstream install/relink support.
devkit-finalize-elf "${PREFIX}"
