#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

# Keep this early runtime limited to builtins, CRT objects and the unwinder.
# The Clang recipe builds the optional compiler-rt runtimes later.
# Building the unwinder must not pull in the previous unwinder by default.
LDFLAGS="--unwindlib=none" \
devkit_cmake_configure_package -S "${SRC_DIR}/llvm-libgcc" -B build \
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

# Select the libgcc-compatible libraries and the separate compiler-rt CRT
# target explicitly. The llvm-libgcc target itself has no CRT dependency.
cmake --build build --target llvm-libgcc crt --parallel "${CPU_COUNT}"
devkit_cmake_install build --component llvm-libgcc
devkit_cmake_install build --component clang_rt.crtbegin-x86_64
devkit_cmake_install build --component clang_rt.crtend-x86_64
devkit_cmake_install build --component unwind-headers
devkit_finish_install
