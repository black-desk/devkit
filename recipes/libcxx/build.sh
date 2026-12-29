#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

: "${SYSROOT_TRIPLET:?rattler-build must provide sysroot_triplet}"
: "${LIBCXX_VERSION:?rattler-build must provide LIBCXX_VERSION}"
# Building libc++ itself must not inherit clang.cfg's installed libc++
# include path: C wrapper include_next would select the old wrappers.
COMMON_FLAGS="--no-default-config --sysroot=${SYSROOT} --gcc-toolchain=${BUILD_PREFIX}/lib/devkit/share/devkit/no-gcc -O2 -fPIC --rtlib=compiler-rt"
COMMON_FLAGS="--start-no-unused-arguments ${COMMON_FLAGS} --end-no-unused-arguments"
LINK_FLAGS="${DEVKIT_LINK_FLAGS} --unwindlib=none -L${PREFIX}/lib/devkit/lib"

CFLAGS="${COMMON_FLAGS}" CXXFLAGS="${COMMON_FLAGS} -nostdinc++ -nostdlib++" \
LDFLAGS="${LINK_FLAGS}" DEVKIT_CMAKE_TARGET="${SYSROOT_TRIPLET}" \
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

# USE_LLVM_UNWINDER=OFF means use the separately packaged system interface;
# its gcc_s name is supplied by llvm-libgcc, not the GNU implementation.
cmake --build build --parallel "${CPU_COUNT}"
cmake --install build
