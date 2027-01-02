#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export CFLAGS="${CFLAGS} -Wall -Winline -D_FILE_OFFSET_BITS=64"
# Upstream's default target runs the compression fixtures. Build the binaries
# explicitly, then run the fixtures after the parallel build completes.
make -j"${CPU_COUNT}" CC="${CC}" AR="${AR}" RANLIB="${RANLIB}" \
  CFLAGS="${CFLAGS}" LDFLAGS="${LDFLAGS}" libbz2.a bzip2 bzip2recover
make test CC="${CC}" AR="${AR}" RANLIB="${RANLIB}" \
  CFLAGS="${CFLAGS}" LDFLAGS="${LDFLAGS}"
make install PREFIX="${DEVKIT_INSTALL_PREFIX}" \
  BINDIR="${DEVKIT_INSTALL_PREFIX}/bin" LIBDIR="${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib" \
  INCLUDEDIR="${DEVKIT_INSTALL_PREFIX}/lib/devkit/include/bzip2-${LIBRARY_VERSION}" \
  MANDIR="${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/man" \
  CC="${CC}" AR="${AR}" RANLIB="${RANLIB}" \
  CFLAGS="${CFLAGS}" LDFLAGS="${LDFLAGS}"
# The main Makefile installs the static archive. The separate shared-library
# Makefile has no install target, so install the ELF and its SONAME link here.
make -f Makefile-libbz2_so -j"${CPU_COUNT}" CC="${CC}" \
  CFLAGS="${CFLAGS}" LDFLAGS="${LDFLAGS}"
install -m 0755 libbz2.so.1.0.8 "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/"
ln -s libbz2.so.1.0.8 "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/libbz2.so.1.0"
ln -s libbz2.so.1.0 "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/libbz2.so"
# Check that bzip2-shared can decompress using the build-tree libbz2.so.1.0.
LD_LIBRARY_PATH="${PWD}" ./bzip2-shared -dc sample1.bz2 >shared-result
cmp sample1.ref shared-result
devkit_finish_install
