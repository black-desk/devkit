: "${BUILD_PREFIX:?rattler-build must provide BUILD_PREFIX}"
: "${PREFIX:?rattler-build must provide PREFIX}"

export SYSROOT_TRIPLET="${SYSROOT_TRIPLET:-x86_64-pc-linux-gnu}"
export SYSROOT="${BUILD_PREFIX}/${SYSROOT_TRIPLET}/sysroot"
export CC="${BUILD_PREFIX}/bin/clang"
export CXX="${BUILD_PREFIX}/bin/clang++"
export LD="${BUILD_PREFIX}/bin/ld.lld"
export AR="${BUILD_PREFIX}/bin/llvm-ar"
export RANLIB="${BUILD_PREFIX}/bin/llvm-ranlib"
export NM="${BUILD_PREFIX}/bin/llvm-nm"
export STRIP="${BUILD_PREFIX}/bin/llvm-strip"
export OBJCOPY="${BUILD_PREFIX}/bin/llvm-objcopy"
export OBJDUMP="${BUILD_PREFIX}/bin/llvm-objdump"
export READELF="${BUILD_PREFIX}/bin/llvm-readelf"
DEVKIT_CLANG_CONFIG="${BUILD_PREFIX}/lib/devkit/share/devkit/clang.cfg"
DEVKIT_CLANG_FLAGS="--no-default-config --config=${DEVKIT_CLANG_CONFIG}"

# clang.cfg supplies the libc++ headers. A second include tree breaks include_next.
export CFLAGS="${DEVKIT_CLANG_FLAGS} -O2 -fPIC"
export CXXFLAGS="${CFLAGS}"
export CPPFLAGS="${DEVKIT_CLANG_FLAGS}"
export ASMFLAGS="${CFLAGS}"
DEVKIT_HOST_LINK_FLAGS="-L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib"
export LDFLAGS="${DEVKIT_CLANG_FLAGS} ${DEVKIT_HOST_LINK_FLAGS}"

# Use these when passing linker flags separately from clang.cfg. Put recipe
# overrides after the defaults so the last driver option wins.
DEVKIT_LINK_FLAGS="--ld-path=${LD} --rtlib=compiler-rt --unwindlib=libunwind -Wl,-rpath-link,${SYSROOT}/lib64"

if [[ ! -d "${SYSROOT}" ]]; then
  printf 'Missing sysroot directory: %s\n' "${SYSROOT}" >&2
  return 1
fi
for devkit_tool in "${CC}" "${CXX}" "${LD}"; do
  if [[ ! -x "${devkit_tool}" ]]; then
    printf 'Missing executable: %s\n' "${devkit_tool}" >&2
    unset devkit_tool
    return 1
  fi
done
unset devkit_tool
