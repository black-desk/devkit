#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
# clang-env exports LDFLAGS so upstream can append target-specific options,
# including -pthread for the multithreaded CLI.
make -j"${CPU_COUNT}" PREFIX="${PREFIX}" libdir="${PREFIX}/lib/devkit/lib" DATAROOTDIR="${PREFIX}/lib/devkit/share" INCLUDEDIR="${PREFIX}/lib/devkit/include/lz4-${LIBRARY_VERSION}"
# Build just the generator needed for the CLI compression probes below.
make -C tests datagen
# Preserve conda-forge's corpus, including large and linked blocks.
tests/datagen -g0 | ./lz4 -v | ./lz4 -t
tests/datagen -g16KB | ./lz4 -9 | ./lz4 -t
tests/datagen | ./lz4 | ./lz4 -t
tests/datagen -g6M -P99 | ./lz4 -9BD | ./lz4 -t
tests/datagen -g17M | ./lz4 -9v | ./lz4 -qt
tests/datagen -g33M | ./lz4 --no-frame-crc | ./lz4 -t
tests/datagen -g256MB | ./lz4 -vqB4D | ./lz4 -t
make DESTDIR="${DEVKIT_DESTDIR}" install PREFIX="${PREFIX}" libdir="${PREFIX}/lib/devkit/lib" DATAROOTDIR="${PREFIX}/lib/devkit/share" PKGCONFIGDIR="${PREFIX}/lib/devkit/lib/pkgconfig" INCLUDEDIR="${PREFIX}/lib/devkit/include/lz4-${LIBRARY_VERSION}"
devkit_finish_install
