#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

export PATH="${BUILD_PREFIX}/bin:${PATH}"
export CFLAGS="${DEVKIT_CLANG_FLAGS} -O2 -fPIC"
export CPPFLAGS=""
export LDFLAGS="-L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib"
export PKG_CONFIG="${BUILD_PREFIX}/bin/pkg-config"
export PKG_CONFIG_LIBDIR="${PREFIX}/lib/devkit/lib/pkgconfig"
export PKG_CONFIG_PATH="${PKG_CONFIG_LIBDIR}"

devkit_cmake_configure_package -S . -B build \
	-DCMAKE_INSTALL_INCLUDEDIR="lib/devkit/include/lua-lpeg-1.1.0" \
	"-DCMAKE_INSTALL_RPATH=\$ORIGIN" \
	-DBUILD_SHARED_LIBS=ON \
	-DLUAJIT_INCLUDE_DIR="${PREFIX}/lib/devkit/include/luajit-2.1.1774638290" \
	-DLUAJIT_LIBRARY="${PREFIX}/lib/devkit/lib/libluajit-5.1.so"
cmake --build build --parallel "${CPU_COUNT}"
cmake --install build
mkdir -p "${PREFIX}/lib/devkit/lib/lua/5.1"
ln -sfn ../../liblpeg.so "${PREFIX}/lib/devkit/lib/lua/5.1/lpeg.so"
