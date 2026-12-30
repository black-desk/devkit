#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
# Make expands $$ once; shell quotes preserve the literal loader token.
# Keep flags in the environment: command-line LDFLAGS suppress upstream
# target-specific additions, including -pthread for the multithreaded CLI.
NATIVE_LDFLAGS="${LDFLAGS} -Wl,--enable-new-dtags,-rpath,'\$\$ORIGIN:\$\$ORIGIN/../lib/devkit/lib'"
LDFLAGS="${NATIVE_LDFLAGS}" make -j"${CPU_COUNT}" PREFIX="${PREFIX}" libdir="${PREFIX}/lib/devkit/lib" DATAROOTDIR="${PREFIX}/lib/devkit/share" INCLUDEDIR="${PREFIX}/lib/devkit/include/lz4-${LIBRARY_VERSION}"
# Build just the generator needed for the CLI compression probes below.
LDFLAGS="${NATIVE_LDFLAGS}" make -C tests datagen
# Preserve conda-forge's corpus, including large and linked blocks.
tests/datagen -g0 | ./lz4 -v | ./lz4 -t
tests/datagen -g16KB | ./lz4 -9 | ./lz4 -t
tests/datagen | ./lz4 | ./lz4 -t
tests/datagen -g6M -P99 | ./lz4 -9BD | ./lz4 -t
tests/datagen -g17M | ./lz4 -9v | ./lz4 -qt
tests/datagen -g33M | ./lz4 --no-frame-crc | ./lz4 -t
tests/datagen -g256MB | ./lz4 -vqB4D | ./lz4 -t
LDFLAGS="${NATIVE_LDFLAGS}" make install PREFIX="${PREFIX}" libdir="${PREFIX}/lib/devkit/lib" DATAROOTDIR="${PREFIX}/lib/devkit/share" PKGCONFIGDIR="${PREFIX}/lib/devkit/lib/pkgconfig" INCLUDEDIR="${PREFIX}/lib/devkit/include/lz4-${LIBRARY_VERSION}"
