# Source this helper in a recipe's build environment. SYSROOT_TRIPLET selects
# the target ABI, and SYSROOT locates its headers and link inputs. CC, CXX, LD
# and the other LLVM tool variables point into BUILD_PREFIX.
#
# CFLAGS, CXXFLAGS and ASMFLAGS select the channel toolchain with -O2 and -fPIC.
# CPPFLAGS selects the channel's clang.cfg for standalone preprocessing.
# LDFLAGS carries that configuration plus the host library search paths.
# Override these variables after sourcing. Append options that take the last
# value and replace the variable when the build needs a different Clang config.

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

export CPPFLAGS="--no-default-config --config=${BUILD_PREFIX}/lib/devkit/share/devkit/clang.cfg"
export CFLAGS="${CPPFLAGS} -O2 -fPIC"
export CXXFLAGS="${CFLAGS}"
export ASMFLAGS="${CFLAGS}"
export LDFLAGS="${CPPFLAGS} -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib"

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
