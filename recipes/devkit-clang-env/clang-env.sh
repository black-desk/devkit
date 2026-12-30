# Source this helper in a recipe's build environment. SYSROOT_TRIPLET selects
# the target ABI, and SYSROOT locates its headers and link inputs. CC, CXX, LD
# and the other LLVM tool variables point into BUILD_PREFIX.
#
# CFLAGS, CXXFLAGS and ASMFLAGS select the channel toolchain with -O2 and -fPIC.
# CPPFLAGS carries the driver configuration for standalone preprocessing.
# LDFLAGS carries that configuration plus the host library search paths.
# Append recipe-specific options to these standard variables after sourcing.
#
# DEVKIT_CLANG_CONFIG locates the installed Clang config. DEVKIT_CLANG_FLAGS
# holds the driver options for the selected configuration. Use it for direct
# Clang calls that need just the toolchain settings. DEVKIT_HOST_LINK_FLAGS
# holds only the search paths for libraries installed under PREFIX. Use it for
# link steps whose compiler flags already load the channel configuration.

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

# Set DEVKIT_CLANG_USE_INSTALLED_LIBCXX=0 when building libc++ itself.
# Its include_next wrappers must resolve against the new headers and sysroot.
if [[ "${DEVKIT_CLANG_USE_INSTALLED_LIBCXX:-1}" == 0 ]]; then
  DEVKIT_CLANG_FLAGS="--start-no-unused-arguments --no-default-config --sysroot=${SYSROOT}"
  DEVKIT_CLANG_FLAGS+=" --gcc-toolchain=${BUILD_PREFIX}/lib/devkit/share/devkit/no-gcc"
  DEVKIT_CLANG_FLAGS+=" --ld-path=${LD} --rtlib=compiler-rt --unwindlib=libunwind"
  DEVKIT_CLANG_FLAGS+=" -Wl,-rpath-link,${SYSROOT}/lib64 --end-no-unused-arguments"
fi

export CFLAGS="${DEVKIT_CLANG_FLAGS} -O2 -fPIC"
export CXXFLAGS="${CFLAGS}"
export CPPFLAGS="${DEVKIT_CLANG_FLAGS}"
export ASMFLAGS="${CFLAGS}"
DEVKIT_HOST_LINK_FLAGS="-L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib"
export LDFLAGS="${DEVKIT_CLANG_FLAGS} ${DEVKIT_HOST_LINK_FLAGS}"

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
