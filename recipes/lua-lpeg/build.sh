#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

export CPPFLAGS=""
export LDFLAGS="-L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib"

devkit_cmake_configure_package -S . -B build \
	-DCMAKE_INSTALL_INCLUDEDIR="lib/devkit/include/lua-lpeg-1.1.0" \
	-DBUILD_SHARED_LIBS=ON \
	-DLUAJIT_INCLUDE_DIR="${PREFIX}/lib/devkit/include/luajit-2.1.1774638290" \
	-DLUAJIT_LIBRARY="${PREFIX}/lib/devkit/lib/libluajit-5.1.so"
cmake --build build --parallel "${CPU_COUNT}"
devkit_cmake_install build
# Lua's C module loader looks for lpeg.so in the 5.1 module directory.
mkdir -p "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/lua/5.1"
ln -sfn ../../liblpeg.so "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/lua/5.1/lpeg.so"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
