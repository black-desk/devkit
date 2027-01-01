#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

COMMON_FLAGS="--start-no-unused-arguments ${CFLAGS} --rtlib=compiler-rt --end-no-unused-arguments"
# Link the compiler and its runtimes with the channel unwinder explicitly.
# --unwindlib=none suppresses the driver's automatic unwinder selection.
LINK_FLAGS="-L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib --unwindlib=none -lgcc_s"

# CLANG_DEFAULT_* sets the installed driver's defaults for user projects.
# Channel recipes opt in to libc++ and LLD through clang.cfg.
CFLAGS="${COMMON_FLAGS}" CXXFLAGS="${COMMON_FLAGS}" \
ASMFLAGS="${COMMON_FLAGS}" LDFLAGS="${LINK_FLAGS}" \
devkit_cmake_configure_package -S "${SRC_DIR}/llvm" -B build \
  -DCMAKE_INSTALL_INCLUDEDIR=lib/devkit/include \
  -DCMAKE_INSTALL_PACKAGEDIR=lib/devkit/lib/cmake \
  -DLLVM_LIBDIR_SUFFIX=/devkit/lib \
  -DLLVM_ENABLE_PROJECTS="clang;lld" \
  -DLLVM_TARGETS_TO_BUILD=all \
  -DLLVM_BUILD_LLVM_DYLIB=ON \
  -DLLVM_LINK_LLVM_DYLIB=ON \
  -DLLVM_PARALLEL_LINK_JOBS=2 \
  -DLLVM_ENABLE_LIBCXX=ON \
  -DLLVM_INCLUDE_TESTS=OFF \
  -DLLVM_INCLUDE_BENCHMARKS=OFF \
  -DLLVM_INCLUDE_EXAMPLES=OFF \
  -DLLVM_ENABLE_BINDINGS=OFF \
  -DLLVM_ENABLE_ZLIB=FORCE_ON \
  -DZLIB_INCLUDE_DIR="${PREFIX}/lib/devkit/include/zlib-1.3.2" \
  -DZLIB_LIBRARY="${PREFIX}/lib/devkit/lib/libz.so" \
  -DLLVM_ENABLE_ZSTD=FORCE_ON \
  -Dzstd_INCLUDE_DIR="${PREFIX}/lib/devkit/include/zstd-1.5.7" \
  -Dzstd_LIBRARY="${PREFIX}/lib/devkit/lib/libzstd.so" \
  -DLLVM_ENABLE_LIBXML2=FORCE_ON \
  -DLIBXML2_INCLUDE_DIR="${PREFIX}/lib/devkit/include/libxml2-2.15.4/libxml2" \
  -DLIBXML2_LIBRARY="${PREFIX}/lib/devkit/lib/libxml2.so" \
  -DLLVM_ENABLE_RTTI=ON \
  -DLLVM_ENABLE_BACKTRACES=ON \
  -DLLVM_ENABLE_DUMP=ON \
  -DLLVM_USE_INTEL_JITEVENTS=ON \
  -DLLVM_INSTALL_UTILS=ON \
  -DLLVM_ENABLE_LIBEDIT=OFF \
  -DLLVM_ENABLE_TERMINFO=OFF \
  -DCLANG_DEFAULT_PIE_ON_LINUX=ON \
  -DCLANG_DEFAULT_CXX_STDLIB=libstdc++ \
  -DCLANG_DEFAULT_LINKER=/usr/bin/ld

# Use every CPU made available by the build runner. The separate LLVM link
# pool still limits concurrent memory-heavy link tasks to two.
JOBS="${CPU_COUNT}"
cmake --build build --parallel "${JOBS}"
devkit_cmake_install build
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
# llvm-config runs from the private tool directory, three levels below lib/devkit.
patchelf --set-rpath '$ORIGIN/../../../lib' "${DEVKIT_INSTALL_PREFIX}/lib/devkit/libexec/llvm/bin/llvm-config"

# Keep the early bootstrap unwinder minimal; user-facing compiler runtimes
# are built here, after channel libc++ is available, without a dependency cycle.
source "${RECIPE_DIR}/build-runtimes.sh"

# Runtime objects are owned by llvm-libgcc, not duplicated in the compiler.
mkdir -p "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/clang/23/lib"
ln -s ../../../linux "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/clang/23/lib/linux"

install -d "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/devkit"
install -m 0644 "${RECIPE_DIR}/clang.cfg" "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/devkit/clang.cfg"
for driver in clang clang++; do
  install -m 0644 "${RECIPE_DIR}/host.cfg" "${DEVKIT_INSTALL_PREFIX}/bin/${driver}.cfg"
done
devkit_finish_install
