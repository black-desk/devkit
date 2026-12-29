#!/usr/bin/env bash
set -euxo pipefail

: "${SYSROOT_TRIPLET:?rattler-build must provide sysroot_triplet}"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

COMMON_FLAGS="${DEVKIT_CLANG_FLAGS} -O2 -fPIC"
# Building the unwinder must not pull in the previous unwinder by default.
LINK_FLAGS="${DEVKIT_LINK_FLAGS} --unwindlib=none"

cmake -S "${SRC_DIR}/llvm-libgcc" -B build -G Ninja \
  -DCMAKE_PREFIX_PATH="${PREFIX}/lib/devkit" \
  -DCMAKE_INSTALL_RPATH_USE_LINK_PATH=OFF \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="${PREFIX}" \
  -DCMAKE_INSTALL_DATAROOTDIR=lib/devkit/share \
  -DCMAKE_INSTALL_LIBEXECDIR=lib/devkit/libexec \
  -DCMAKE_INSTALL_LIBDIR=lib/devkit/lib \
  -DCMAKE_BUILD_RPATH="${PREFIX}/lib/devkit/lib" \
  -DCMAKE_INSTALL_RPATH='$ORIGIN' \
  -DCMAKE_C_COMPILER="${CC}" \
  -DCMAKE_CXX_COMPILER="${CXX}" \
  -DCMAKE_ASM_COMPILER="${CC}" \
  -DCMAKE_AR="${AR}" \
  -DCMAKE_RANLIB="${RANLIB}" \
  -DCMAKE_NM="${NM}" \
  -DCMAKE_C_COMPILER_TARGET=x86_64-pc-linux-gnu \
  -DCMAKE_CXX_COMPILER_TARGET=x86_64-pc-linux-gnu \
  -DCMAKE_ASM_COMPILER_TARGET=x86_64-pc-linux-gnu \
  -DCMAKE_FIND_ROOT_PATH="${SYSROOT};${BUILD_PREFIX}" \
  -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY \
  -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY \
  -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY \
  -DCMAKE_C_FLAGS="${COMMON_FLAGS}" \
  -DCMAKE_CXX_FLAGS="${COMMON_FLAGS}" \
  -DCMAKE_ASM_FLAGS="${COMMON_FLAGS}" \
  -DCMAKE_EXE_LINKER_FLAGS="${LINK_FLAGS}" \
  -DCMAKE_SHARED_LINKER_FLAGS="${LINK_FLAGS}" \
  -DCMAKE_MODULE_LINKER_FLAGS="${LINK_FLAGS}" \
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
