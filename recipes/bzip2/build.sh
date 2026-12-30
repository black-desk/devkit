#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
# Make expands $$ once; shell quotes preserve the literal loader token.
NATIVE_LDFLAGS="${LDFLAGS} -Wl,--enable-new-dtags,-rpath,'\$\$ORIGIN:\$\$ORIGIN/../lib/devkit/lib'"
export CFLAGS="${CFLAGS} -Wall -Winline -D_FILE_OFFSET_BITS=64"
# Upstream's default target runs the compression fixtures. Build the binaries
# explicitly, then run the fixtures after the parallel build completes.
make -j"${CPU_COUNT}" CC="${CC}" AR="${AR}" RANLIB="${RANLIB}" \
  CFLAGS="${CFLAGS}" LDFLAGS="${NATIVE_LDFLAGS}" libbz2.a bzip2 bzip2recover
make test CC="${CC}" AR="${AR}" RANLIB="${RANLIB}" \
  CFLAGS="${CFLAGS}" LDFLAGS="${NATIVE_LDFLAGS}"
make install PREFIX="${PREFIX}" \
  BINDIR="${PREFIX}/bin" LIBDIR="${PREFIX}/lib/devkit/lib" \
  INCLUDEDIR="${PREFIX}/lib/devkit/include/bzip2-${LIBRARY_VERSION}" \
  MANDIR="${PREFIX}/lib/devkit/share/man" \
  CC="${CC}" AR="${AR}" RANLIB="${RANLIB}" \
  CFLAGS="${CFLAGS}" LDFLAGS="${NATIVE_LDFLAGS}"
# The main Makefile installs the static archive. The separate shared-library
# Makefile has no install target, so install the ELF and its SONAME link here.
make -f Makefile-libbz2_so -j"${CPU_COUNT}" CC="${CC}" \
  CFLAGS="${CFLAGS}" LDFLAGS="${NATIVE_LDFLAGS}"
install -m 0755 libbz2.so.1.0.8 "${PREFIX}/lib/devkit/lib/"
ln -s libbz2.so.1.0.8 "${PREFIX}/lib/devkit/lib/libbz2.so.1.0"
ln -s libbz2.so.1.0 "${PREFIX}/lib/devkit/lib/libbz2.so"
# Exercise the shared-library executable before package relocation.
./bzip2-shared -dc sample1.bz2 >shared-result
cmp sample1.ref shared-result
