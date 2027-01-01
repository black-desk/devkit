#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

export CPPFLAGS=""
export LDFLAGS="-L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib"

# Lua can open the library via lib/lua/5.1/luv.so. The loader uses that
# directory as ORIGIN, so the second entry reaches its libuv dependency.
devkit_cmake_configure_package -S . -B build \
	-DCMAKE_INSTALL_INCLUDEDIR="lib/devkit/include/luv-1.52.1" \
	"-DCMAKE_INSTALL_RPATH=\$ORIGIN;\$ORIGIN/../.." \
	-DBUILD_SHARED_LIBS=ON \
	-DLUA_BUILD_TYPE=System -DWITH_LUA_ENGINE=LuaJIT \
	-DWITH_SHARED_LIBUV=ON -DBUILD_MODULE=OFF -DBUILD_STATIC_LIBS=OFF \
	-DLUA_COMPAT53_DIR="${PREFIX}/lib/devkit/include/lua-compat-5.3-0.13" \
	-DLUAJIT_INCLUDE_DIR="${PREFIX}/lib/devkit/include/luajit-2.1.1774638290" \
	-DLUAJIT_LIBRARIES="${PREFIX}/lib/devkit/lib/libluajit-5.1.so" \
	-DLIBUV_INCLUDE_DIR="${PREFIX}/lib/devkit/include/libuv-1.52.1" \
	-DLIBUV_LIBRARIES="${PREFIX}/lib/devkit/lib/libuv.so" \
	-DSHAREDLIBS_INSTALL_LIB_DIR="${PREFIX}/lib/devkit/lib" \
	-DSHAREDLIBS_INSTALL_INC_DIR="${PREFIX}/lib/devkit/include/luv-1.52.1/luv"
cmake --build build --parallel "${CPU_COUNT}"
devkit_cmake_install build
# Expose the shared library to require('luv') through Lua's module directory.
mkdir -p "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/lua/5.1"
ln -sfn ../../libluv.so "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/lua/5.1/luv.so"
devkit_finish_install
