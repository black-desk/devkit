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
# Make expands $$ once; shell quotes preserve the literal loader token.
export LDFLAGS="${DEVKIT_CLANG_FLAGS} -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib"
# Keep flags in the environment: command-line LDFLAGS suppress upstream
# target-specific additions, including -pthread for the multithreaded CLI.
NATIVE_LDFLAGS="${LDFLAGS} -Wl,--enable-new-dtags,-rpath,'\$\$ORIGIN:\$\$ORIGIN/../lib/devkit/lib'"
LDFLAGS="${NATIVE_LDFLAGS}" make -j"${CPU_COUNT}" PREFIX="${PREFIX}" libdir="${PREFIX}/lib/devkit/lib" DATAROOTDIR="${PREFIX}/lib/devkit/share" INCLUDEDIR="${PREFIX}/lib/devkit/include/lz4-${LIBRARY_VERSION}"
if [[ "${DEVKIT_RUN_TESTS:-1}" == 1 ]]; then
  LDFLAGS="${NATIVE_LDFLAGS}" make -C tests datagen
  # Preserve conda-forge's corpus, including large and linked blocks.
  tests/datagen -g0 | ./lz4 -v | ./lz4 -t
  tests/datagen -g16KB | ./lz4 -9 | ./lz4 -t
  tests/datagen | ./lz4 | ./lz4 -t
  tests/datagen -g6M -P99 | ./lz4 -9BD | ./lz4 -t
  tests/datagen -g17M | ./lz4 -9v | ./lz4 -qt
  tests/datagen -g33M | ./lz4 --no-frame-crc | ./lz4 -t
  tests/datagen -g256MB | ./lz4 -vqB4D | ./lz4 -t
fi
LDFLAGS="${NATIVE_LDFLAGS}" make install PREFIX="${PREFIX}" libdir="${PREFIX}/lib/devkit/lib" DATAROOTDIR="${PREFIX}/lib/devkit/share" PKGCONFIGDIR="${PREFIX}/lib/devkit/lib/pkgconfig" INCLUDEDIR="${PREFIX}/lib/devkit/include/lz4-${LIBRARY_VERSION}"
