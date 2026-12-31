#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
# Keep the threaded library and command-line tools. Build the static archive
# with PIC so consumers can link it into a shared object. The installed probes
# cover the library without adding GoogleTest to the bootstrap environment.
devkit_cmake_configure_package -S . -B build \
  -DCMAKE_INSTALL_INCLUDEDIR="lib/devkit/include/c-ares-${LIBRARY_VERSION}" \
  -DCARES_SHARED=ON -DCARES_STATIC=ON -DCARES_STATIC_PIC=ON -DCARES_THREADS=ON
cmake --build build --parallel "${CPU_COUNT}"
cmake --install build
devkit-finalize-elf "${PREFIX}"

# The shared library uses only glibc. The installed command needs RUNPATH.
patchelf --remove-rpath "$(realpath "${PREFIX}/lib/devkit/lib/libcares.so.2")"
