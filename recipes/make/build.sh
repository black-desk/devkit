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

# Refresh Autotools platform detection before configure.
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/config.guess" ./build-aux/config.guess
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/config.sub" ./build-aux/config.sub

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

./configure \
  --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/make-${LIBRARY_VERSION}" \
  --disable-dependency-tracking

# GNU Make's source tree can bootstrap itself without an existing make.
bash build.sh
if [[ "${DEVKIT_RUN_TESTS:-1}" == 1 ]]; then
  ./make check
fi
mv make bootstrap-make
./bootstrap-make -j"${CPU_COUNT}" LDFLAGS="${LDFLAGS} -Wl,--enable-new-dtags,-rpath,'\$\$ORIGIN/../lib/devkit/lib'"
./make install

# Preserve relocatable DT_RUNPATH; package tests run without loader overrides.

# The supported includedir option already installs this package's only development
# interface, gnumake.h, at its final isolated path. No post-install moves needed.
