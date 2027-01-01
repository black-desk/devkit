#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

: "${LIBCXX_VERSION:?rattler-build must provide LIBCXX_VERSION}"
# Select the sysroot directly so include_next in the new libc++ wrappers
# cannot find the old libc++ include tree from clang.cfg.
toolchain_flags=(
  --start-no-unused-arguments
  --no-default-config
  "--sysroot=${SYSROOT}"
  "--gcc-toolchain=${BUILD_PREFIX}/lib/devkit/share/devkit/no-gcc"
  "--ld-path=${LD}"
  --rtlib=compiler-rt
  "-Wl,-rpath-link,${SYSROOT}/lib64"
  --end-no-unused-arguments
)
export CPPFLAGS="${toolchain_flags[*]}"
export CFLAGS="${CPPFLAGS} -O2 -fPIC"
export CXXFLAGS="${CFLAGS} -nostdinc++ -nostdlib++"
export ASMFLAGS="${CFLAGS}"
export LDFLAGS="${CPPFLAGS} -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib --unwindlib=none"

# libc++abi uses the externally packaged unwinder through the libgcc_s
# interface. That interface is provided by the channel's llvm-libgcc.
# libc++ precedes patchelf and the ELF finalizer in the bootstrap order.
devkit_cmake_configure_package -S "${SRC_DIR}/runtimes" -B build \
  '-DCMAKE_INSTALL_RPATH=$ORIGIN' \
  -DLLVM_ENABLE_RUNTIMES="libcxx;libcxxabi" \
  -DLLVM_ENABLE_PER_TARGET_RUNTIME_DIR=OFF \
  -DLIBCXX_INSTALL_LIBRARY_DIR=lib/devkit/lib \
  -DLIBCXX_INSTALL_MODULES_DIR=lib/devkit/share/libc++/v1 \
  -DLIBCXXABI_INSTALL_LIBRARY_DIR=lib/devkit/lib \
  -DLIBCXX_INSTALL_INCLUDE_DIR="lib/devkit/include/libcxx-${LIBCXX_VERSION}/c++/v1" \
  -DLIBCXXABI_INSTALL_INCLUDE_DIR="lib/devkit/include/libcxx-${LIBCXX_VERSION}/c++/v1" \
  -DLIBCXX_INCLUDE_TESTS=OFF \
  -DLIBCXXABI_INCLUDE_TESTS=OFF \
  -DLIBCXX_USE_COMPILER_RT=ON \
  -DLIBCXXABI_USE_COMPILER_RT=ON \
  -DLIBCXXABI_USE_LLVM_UNWINDER=OFF \
  -DLIBCXXABI_HAS_GCC_S_LIB=ON

cmake --build build --parallel "${CPU_COUNT}"
devkit_cmake_install build
devkit_finish_install
