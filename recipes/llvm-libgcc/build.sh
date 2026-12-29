#!/usr/bin/env bash
set -euxo pipefail

: "${SYSROOT_TRIPLET:?rattler-build must provide sysroot_triplet}"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

COMMON_FLAGS="${DEVKIT_CLANG_FLAGS} -O2 -fPIC"
# Building the unwinder must not pull in the previous unwinder by default.
CFLAGS="${COMMON_FLAGS}" CXXFLAGS="${COMMON_FLAGS}" ASM="${CC}" \
ASMFLAGS="${COMMON_FLAGS}" LDFLAGS="${DEVKIT_LINK_FLAGS} --unwindlib=none" \
DEVKIT_CMAKE_TARGET="${SYSROOT_TRIPLET}" \
devkit_cmake_configure_package -S "${SRC_DIR}/llvm-libgcc" -B build \
  -DCMAKE_INSTALL_RPATH='$ORIGIN' \
  -DLLVM_LIBGCC_INSTALL_LIBRARY_DIR:STRING=lib/devkit/lib \
  -DLIBUNWIND_INSTALL_LIBRARY_DIR=lib/devkit/lib \
  -DLLVM_LIBGCC_EXPLICIT_OPT_IN=Yes \
  -DLLVM_ENABLE_PER_TARGET_RUNTIME_DIR=OFF \
  -DCOMPILER_RT_INSTALL_LIBRARY_DIR="${PREFIX}/lib/devkit/lib/linux" \
  -DCOMPILER_RT_DEFAULT_TARGET_ONLY=ON \
  -DCOMPILER_RT_BUILD_SANITIZERS=OFF \
  -DCOMPILER_RT_BUILD_XRAY=OFF \
  -DCOMPILER_RT_BUILD_LIBFUZZER=OFF \
  -DCOMPILER_RT_BUILD_PROFILE=OFF \
  -DCOMPILER_RT_BUILD_ORC=OFF \
  -DCOMPILER_RT_INCLUDE_TESTS=OFF \
  -DLIBUNWIND_INSTALL_INCLUDE_DIR="lib/devkit/include/libunwind-23.1.3" \
  -DLIBUNWIND_INCLUDE_TESTS=OFF

cmake --build build --target llvm-libgcc crt --parallel "${CPU_COUNT}"
cmake --install build --component llvm-libgcc
cmake --install build --component clang_rt.crtbegin-x86_64
cmake --install build --component clang_rt.crtend-x86_64
cmake --install build --component unwind-headers

# llvm-libgcc installs builtins itself; catch a misplaced archive or dangling
# static alias before completing the early bootstrap package.
test -f "${PREFIX}/lib/devkit/lib/linux/libclang_rt.builtins-x86_64.a"
test -f "${PREFIX}/lib/devkit/lib/libgcc.a"
test -f "${PREFIX}/lib/devkit/lib/linux/clang_rt.crtbegin-x86_64.o"
test -f "${PREFIX}/lib/devkit/lib/linux/clang_rt.crtend-x86_64.o"
