#!/usr/bin/env bash
set -euxo pipefail

# Bootstrap skips suites in dirty/result; standalone builds run them by default.
case "${DEVKIT_RUN_TESTS:-1}" in
  0 | 1) ;;
  *)
    printf 'error: DEVKIT_RUN_TESTS must be 0 or 1\n' >&2
    exit 1
    ;;
esac

: "${PKGCONF_VERSION:?rattler-build must provide PKGCONF_VERSION}"
: "${SYSROOT_TRIPLET:?rattler-build must provide SYSROOT_TRIPLET}"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export SYSROOT="${BUILD_PREFIX}/${SYSROOT_TRIPLET:-x86_64-pc-linux-gnu}/sysroot"

# The bootstrap closure builds with clang-minimal, a content package under
# libexec; only the seed installs its compiler into bin/.
if [[ "${SYSROOT_TRIPLET:-}" == x86_64-conda-linux-gnu ]]; then
  DEVKIT_TOOLCHAIN="${BUILD_PREFIX}/bin"
  DEVKIT_CLANG_CFG="${BUILD_PREFIX}/lib/devkit/share/devkit/clang.cfg"
else
  DEVKIT_TOOLCHAIN="${BUILD_PREFIX}/lib/devkit/libexec/clang-minimal/bin"
  DEVKIT_CLANG_CFG="${DEVKIT_TOOLCHAIN}/../share/devkit/clang.cfg"
fi
export CC="${DEVKIT_TOOLCHAIN}/clang"
export CXX="${DEVKIT_TOOLCHAIN}/clang++"
if [[ "${SYSROOT_TRIPLET:-}" == x86_64-conda-linux-gnu ]]; then
  # Prepare the fresh seed build environment with unversioned driver names.
  ln -sfn clang-23 "${BUILD_PREFIX}/bin/clang"
  ln -sfn clang++-23 "${BUILD_PREFIX}/bin/clang++"
  DEVKIT_FLAGS="--start-no-unused-arguments --no-default-config --sysroot=${SYSROOT} --gcc-install-dir=${BUILD_PREFIX}/lib/gcc/x86_64-conda-linux-gnu/16.2.0 --rtlib=compiler-rt --unwindlib=none --end-no-unused-arguments"
else
  DEVKIT_FLAGS="--no-default-config --config=${DEVKIT_CLANG_CFG}"
fi
export AR="${DEVKIT_TOOLCHAIN}/llvm-ar"
export RANLIB="${DEVKIT_TOOLCHAIN}/llvm-ranlib"
export NM="${DEVKIT_TOOLCHAIN}/llvm-nm"
export STRIP="${DEVKIT_TOOLCHAIN}/llvm-strip"
export OBJCOPY="${DEVKIT_TOOLCHAIN}/llvm-objcopy"
export OBJDUMP="${DEVKIT_TOOLCHAIN}/llvm-objdump"
export READELF="${DEVKIT_TOOLCHAIN}/llvm-readelf"
export LD="${DEVKIT_TOOLCHAIN}/ld.lld"
export PATH="${DEVKIT_TOOLCHAIN}:${BUILD_PREFIX}/bin:${PATH}"
export CFLAGS="${DEVKIT_FLAGS} -O2 -fPIC"
if [[ "${SYSROOT_TRIPLET:-}" == x86_64-conda-linux-gnu ]]; then
  export CXXFLAGS="${CFLAGS} --start-no-unused-arguments -stdlib=libc++ -nostdinc++ -isystem ${PREFIX}/lib/devkit/include/libcxx-23.1.3/c++/v1 --end-no-unused-arguments"
else
  # clang.cfg already selects libc++ headers. Adding a second copy from the
  # native host prefix breaks C wrapper include_next. Both prefixes select
  # the same libc++ package from the completed input generation.
  export CXXFLAGS="${CFLAGS}"
fi
export CPPFLAGS="${DEVKIT_FLAGS}"
export LDFLAGS="${DEVKIT_FLAGS} --ld-path=${DEVKIT_TOOLCHAIN}/ld.lld -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib -Wl,--enable-new-dtags,-rpath,\$ORIGIN/../lib/devkit/lib"
test -d "${SYSROOT}"
test -x "${CC}"

# Default metadata lookup is host-only; recipes opt in with PKG_CONFIG_LIBDIR.
# Upstream defaults to {prefix}/{libdir}/pkgconfig:{prefix}/{datadir}/pkgconfig;
# with our --prefix that would search the channel. Override it with host paths,
# covering Debian multiarch and lib64 layouts on supported x86_64 Linux hosts.
# Do not derive this list from the build machine.
# with-system-libdir/includedir below filter redundant -L/-I output; they do
# not add metadata search paths. Leave /usr/local paths out of those filters:
# its library directories are not necessarily host linker defaults, and even
# /usr/local/include depends on the host compiler configuration. Preserve the
# explicit flags from .pc files rather than assume those paths are implicit.
meson setup build \
  --buildtype=release \
  --default-library=static \
  --prefix="${PREFIX}" \
  --libdir=lib/devkit/lib \
  --includedir=lib/devkit/include --datadir=lib/devkit/share \
  --libexecdir=lib/devkit/libexec \
  --wrap-mode=nofallback \
  -Dwith-pkg-config-dir=/usr/local/lib/x86_64-linux-gnu/pkgconfig:/usr/local/lib64/pkgconfig:/usr/local/lib/pkgconfig:/usr/local/share/pkgconfig:/usr/lib/x86_64-linux-gnu/pkgconfig:/usr/lib64/pkgconfig:/usr/lib/pkgconfig:/usr/share/pkgconfig \
  -Dwith-system-libdir=/usr/lib/x86_64-linux-gnu:/usr/lib:/usr/lib64 \
  -Dwith-system-includedir=/usr/include

meson compile -C build
if [[ "${DEVKIT_RUN_TESTS:-1}" == 1 ]]; then
  meson test -C build --print-errorlogs
fi

# This package intentionally exposes the command-line interface only. Keeping
# libpkgconf private avoids publishing another ordinary C library interface.
install -d -m 0755 "${PREFIX}/bin"
install -m 0755 build/pkgconf "${PREFIX}/bin/pkgconf"
ln -s pkgconf "${PREFIX}/bin/pkg-config"

# Preserve relocatable DT_RUNPATH; package tests run without loader overrides.
