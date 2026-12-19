#!/usr/bin/env bash
set -euxo pipefail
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
# Make expands $$ once; shell quotes preserve the literal loader token.
export LDFLAGS="${DEVKIT_FLAGS} --ld-path=${DEVKIT_TOOLCHAIN}/ld.lld -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib"
test -d "${SYSROOT}"
test -x "${CC}"
NATIVE_LDFLAGS="${LDFLAGS} -Wl,--enable-new-dtags,-rpath,'\$\$ORIGIN:\$\$ORIGIN/../lib/devkit/lib'"
args=(CC="${CC}" CXX="${CXX}" AR="${AR}"
  CFLAGS="${CFLAGS}" CXXFLAGS="${CXXFLAGS}" CPPFLAGS="${CPPFLAGS} -I."
  LDFLAGS="${NATIVE_LDFLAGS}"
  PREFIX="${PREFIX}" LIBDIR="${PREFIX}/lib/devkit/lib" USRLIBDIR="${PREFIX}/lib/devkit/lib"
  INCLUDEDIR="${PREFIX}/lib/devkit/include/keyutils-${LIBRARY_VERSION}"
  BINDIR="${PREFIX}/bin" SBINDIR="${PREFIX}/lib/devkit/sbin"
  ETCDIR="${PREFIX}/lib/devkit/etc" SHAREDIR="${PREFIX}/lib/devkit/share/keyutils" MANDIR="${PREFIX}/lib/devkit/share/man")
make -j"${CPU_COUNT}" "${args[@]}"
# As in the seed recipe, do not run the kernel/root-dependent integration suite
# in package builders. Validate the library's userspace ABI without keyring writes.
make "${args[@]}" install

# Seed tools retain public-library RPATH. Only dirty supplies runtime SONAME
# aliases for them; result/selfhost install exclusively in the private libdir.
if [[ "${SYSROOT_TRIPLET:-}" == x86_64-conda-linux-gnu ]]; then
  for library in "${PREFIX}/lib/devkit/lib/"libkeyutils.so.*; do
    [[ -f "${library}" ]] || continue
    soname="$(readelf -d "${library}" | sed -n 's/.*(SONAME).*\[\(.*\)\].*/\1/p')"
    [[ -n "${soname}" && "${soname}" != */* ]] || continue
    ln -sfn "devkit/lib/${soname}" "${PREFIX}/lib/${soname}"
  done
fi
