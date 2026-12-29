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

# COMPILE_LUA=OFF embeds the Lua sources instead of string.dump() bytecode:
# the order of bytecode constants follows LuaJIT's per-process string hash, so
# precompiled modules differ from build to build.
devkit_cmake_configure_package -S . -B build \
	-DCMAKE_INSTALL_INCLUDEDIR="lib/devkit/include/neovim-0.12.6" \
	"-DCMAKE_INSTALL_RPATH=\$ORIGIN/../lib/devkit/lib" \
	-DBUILD_SHARED_LIBS=ON \
	-DCOMPILE_LUA=OFF \
	-DCMAKE_INSTALL_MANDIR=lib/devkit/share/man \
	-DDEPS_PREFIX="${SRC_DIR}/no-bundled-deps" \
	-DLUA_PRG="${BUILD_PREFIX}/bin/luajit" \
	-DLUAJIT_INCLUDE_DIR="${PREFIX}/lib/devkit/include/luajit-2.1.1774638290" \
	-DLUAJIT_LIBRARY="${PREFIX}/lib/devkit/lib/libluajit-5.1.so" \
	-DLUV_INCLUDE_DIR="${PREFIX}/lib/devkit/include/luv-1.52.1" \
	-DLUV_LIBRARY="${PREFIX}/lib/devkit/lib/libluv.so" \
	-DLPEG_LIBRARY="${PREFIX}/lib/devkit/lib/liblpeg.so" \
	-DLIBUV_INCLUDE_DIR="${PREFIX}/lib/devkit/include/libuv-1.52.1" \
	-DLIBUV_LIBRARY="${PREFIX}/lib/devkit/lib/libuv.so" \
	-DICONV_INCLUDE_DIR="${PREFIX}/lib/devkit/include/libiconv-1.18" \
	-DICONV_LIBRARY="${PREFIX}/lib/devkit/lib/libiconv.so" \
	-DUNIBILIUM_INCLUDE_DIR="${PREFIX}/lib/devkit/include/unibilium-2.1.2" \
	-DUNIBILIUM_LIBRARY="${PREFIX}/lib/devkit/lib/libunibilium.so" \
	-DUTF8PROC_INCLUDE_DIR="${PREFIX}/lib/devkit/include/libutf8proc-2.11.3" \
	-DUTF8PROC_LIBRARY="${PREFIX}/lib/devkit/lib/libutf8proc.so" \
	-DTREESITTER_INCLUDE_DIR="${PREFIX}/lib/devkit/include/libtree-sitter-0.26.13" \
	-DTREESITTER_LIBRARY="${PREFIX}/lib/devkit/lib/libtree-sitter.so" \
	-DENABLE_TRANSLATIONS=ON
cmake --build build --parallel "${CPU_COUNT}"
cmake --install build
