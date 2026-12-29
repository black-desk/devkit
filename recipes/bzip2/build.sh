#!/usr/bin/env bash
set -euxo pipefail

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
export SYSROOT="${BUILD_PREFIX}/${SYSROOT_TRIPLET:-x86_64-pc-linux-gnu}/sysroot"
export CC="${BUILD_PREFIX}/bin/clang"
export CXX="${BUILD_PREFIX}/bin/clang++"
DEVKIT_FLAGS="--no-default-config --config=${BUILD_PREFIX}/lib/devkit/share/devkit/clang.cfg"
export AR="${BUILD_PREFIX}/bin/llvm-ar"
export RANLIB="${BUILD_PREFIX}/bin/llvm-ranlib"
export NM="${BUILD_PREFIX}/bin/llvm-nm"
export STRIP="${BUILD_PREFIX}/bin/llvm-strip"
export OBJCOPY="${BUILD_PREFIX}/bin/llvm-objcopy"
export OBJDUMP="${BUILD_PREFIX}/bin/llvm-objdump"
export READELF="${BUILD_PREFIX}/bin/llvm-readelf"
export LD="${BUILD_PREFIX}/bin/ld.lld"
export PATH="${BUILD_PREFIX}/bin:${PATH}"
export CFLAGS="${DEVKIT_FLAGS} -O2 -fPIC"
# clang.cfg already selects libc++ headers. Adding a second copy from the
# native host prefix breaks C wrapper include_next. Both prefixes select
# the same libc++ package from the completed input generation.
export CXXFLAGS="${CFLAGS}"
export CPPFLAGS="${DEVKIT_FLAGS}"
# Make expands $$ once; shell quotes preserve the literal loader token.
export LDFLAGS="${DEVKIT_FLAGS} --ld-path=${BUILD_PREFIX}/bin/ld.lld -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib"
test -d "${SYSROOT}"
test -x "${CC}"
NATIVE_LDFLAGS="${LDFLAGS} -Wl,--enable-new-dtags,-rpath,'\$\$ORIGIN:\$\$ORIGIN/../lib/devkit/lib'"
export CFLAGS="${CFLAGS} -Wall -Winline -D_FILE_OFFSET_BITS=64"
# Build libraries/tools separately from the upstream fixture target.
make -j"${CPU_COUNT}" CC="${CC}" AR="${AR}" RANLIB="${RANLIB}" \
  CFLAGS="${CFLAGS}" LDFLAGS="${NATIVE_LDFLAGS}" libbz2.a bzip2 bzip2recover
if [[ "${DEVKIT_RUN_TESTS:-1}" == 1 ]]; then
  make test CC="${CC}" AR="${AR}" RANLIB="${RANLIB}" \
    CFLAGS="${CFLAGS}" LDFLAGS="${NATIVE_LDFLAGS}"
fi
make install PREFIX="${PREFIX}" \
  BINDIR="${PREFIX}/bin" LIBDIR="${PREFIX}/lib/devkit/lib" \
  INCLUDEDIR="${PREFIX}/lib/devkit/include/bzip2-${LIBRARY_VERSION}" \
  MANDIR="${PREFIX}/lib/devkit/share/man" \
  CC="${CC}" AR="${AR}" RANLIB="${RANLIB}" \
  CFLAGS="${CFLAGS}" LDFLAGS="${NATIVE_LDFLAGS}"
make -f Makefile-libbz2_so -j"${CPU_COUNT}" CC="${CC}" \
  CFLAGS="${CFLAGS}" LDFLAGS="${NATIVE_LDFLAGS}"
cp -a libbz2.so.1.0.8 libbz2.so.1.0 "${PREFIX}/lib/devkit/lib/"
ln -s libbz2.so.1.0 "${PREFIX}/lib/devkit/lib/libbz2.so"
# Exercise the shared-library executable before package relocation.
./bzip2-shared -dc sample1.bz2 >shared-result
cmp sample1.ref shared-result
