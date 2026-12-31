#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
# ncurses form.h includes <ncurses/curses.h>, while CMake also includes
# <form.h>; retain both the isolated root and its ncurses subdirectory.
export CFLAGS="${CFLAGS} -isystem ${PREFIX}/lib/devkit/include/ncurses-6.6"
export CXXFLAGS="${CXXFLAGS} -isystem ${PREFIX}/lib/devkit/include/ncurses-6.6"
export LDFLAGS="${LDFLAGS} -pthread -lgcc_s"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"
# CMake itself defaults BUILD_WITH_INSTALL_RPATH to ON. Use a separate
# build-tree RUNPATH for upstream tests. CMake treats the channel libdir as
# an implicit link directory and omits it from its automatic RUNPATH.
# Use the previous-stage CMake, like the forge recipe. "System" libraries here
# mean explicit channel host inputs, confined to PREFIX and the glibc sysroot.
# Program searches use the build environment's PATH without re-rooting it.
# Explicit include paths account for the channel's versioned header directories.
devkit_cmake_configure -S . -B build \
  -DCMAKE_BUILD_WITH_INSTALL_RPATH=OFF \
  -DCMAKE_BUILD_RPATH="${PREFIX}/lib/devkit/lib" \
  -DCMAKE_DATA_DIR=share/cmake-3.31 \
  -DCMAKE_DOC_DIR=lib/devkit/share/doc/cmake-3.31 \
  -DCMAKE_MAN_DIR=lib/devkit/share/man \
  -DCMAKE_INFO_DIR=lib/devkit/share/info \
  -DCMAKE_XDGDATA_DIR=lib/devkit/share \
  -DCMAKE_USE_SYSTEM_LIBRARIES=ON -DCMAKE_USE_SYSTEM_LIBARCHIVE=ON \
  -DCMAKE_USE_SYSTEM_JSONCPP=ON -DCMAKE_USE_SYSTEM_CPPDAP=ON \
  -DCMake_ENABLE_DEBUGGER=ON -DBUILD_CursesDialog=ON -DBUILD_QtDialog=OFF \
  -DBUILD_TESTING=ON \
  -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER \
  -DCURL_INCLUDE_DIR="${PREFIX}/lib/devkit/include/curl-8.22.0" -DCURL_LIBRARY_RELEASE="${PREFIX}/lib/devkit/lib/libcurl.so" \
  -DEXPAT_INCLUDE_DIR="${PREFIX}/lib/devkit/include/expat-2.8.5" -DEXPAT_LIBRARY="${PREFIX}/lib/devkit/lib/libexpat.so" \
  -DLibArchive_INCLUDE_DIR="${PREFIX}/lib/devkit/include/libarchive-3.8.9" -DLibArchive_LIBRARY="${PREFIX}/lib/devkit/lib/libarchive.so" \
  -DJsonCpp_INCLUDE_DIR="${PREFIX}/lib/devkit/include/jsoncpp-1.9.8" -DJsonCpp_LIBRARY="${PREFIX}/lib/devkit/lib/libjsoncpp.so" \
  -Djsoncpp_DIR="${PREFIX}/lib/devkit/lib/cmake/jsoncpp" -Dcppdap_DIR="${PREFIX}/lib/devkit/lib/cmake/cppdap" \
  -DLibUV_INCLUDE_DIR="${PREFIX}/lib/devkit/include/libuv-1.52.1" -DLibUV_LIBRARY="${PREFIX}/lib/devkit/lib/libuv.so" \
  -DLibRHash_INCLUDE_DIR="${PREFIX}/lib/devkit/include/rhash-1.4.6" -DLibRHash_LIBRARY="${PREFIX}/lib/devkit/lib/librhash.so" \
  -DZLIB_INCLUDE_DIR="${PREFIX}/lib/devkit/include/zlib-1.3.2" -DZLIB_LIBRARY="${PREFIX}/lib/devkit/lib/libz.so" \
  -DCURSES_INCLUDE_PATH="${PREFIX}/lib/devkit/include/ncurses-6.6/ncurses" \
  -DCURSES_NCURSES_LIBRARY="${PREFIX}/lib/devkit/lib/libncurses.so" \
  -DCURSES_EXTRA_LIBRARY="${PREFIX}/lib/devkit/lib/libtinfo.so" \
  -DCURSES_FORM_LIBRARY="${PREFIX}/lib/devkit/lib/libform.so" \
  -DCURSES_FORM_INCLUDE_DIR="${PREFIX}/lib/devkit/include/ncurses-6.6/ncurses"
# Fail rather than silently losing external backends or the curses frontend.
for feature in CMAKE_USE_SYSTEM_LIBARCHIVE CMAKE_USE_SYSTEM_JSONCPP CMAKE_USE_SYSTEM_CPPDAP BUILD_CursesDialog CMake_ENABLE_DEBUGGER; do
  grep -q "^${feature}:[^=]*=ON$" build/CMakeCache.txt
done
cmake --build build --parallel "${CPU_COUNT}"
# Match the forge smoke subset; broader tests exercise absent developer tools.
ctest --test-dir build --output-on-failure --parallel "${CPU_COUNT}" -R 'CTestTestParallel|DOWNLOAD'
cmake --install build
"${STRIP}" --strip-unneeded "${PREFIX}/bin/"{cmake,ctest,cpack,ccmake}
devkit-finalize-elf "${PREFIX}"
