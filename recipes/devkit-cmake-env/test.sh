#!/usr/bin/env bash
set -ex

source "${PREFIX}/lib/devkit/share/devkit/cmake-env.sh"
CC=/tools/clang
export AR=/tools/llvm-ar RANLIB=/tools/llvm-ranlib NM=/tools/llvm-nm
SYSROOT_TRIPLET=x86_64-example-linux-gnu
SYSROOT="/tools/${SYSROOT_TRIPLET}/sysroot"
mkdir -p mock-bin
cat >mock-bin/cmake <<'CMAKE'
#!/usr/bin/env bash
set -eu
if [[ "${1}" == --install ]]; then
  printf '%s\n' "${DESTDIR}" "$@"
  exit
fi
printf '%s\n' "${ASM}" "${CMAKE_GENERATOR}" "${CMAKE_BUILD_TYPE}" "${CMAKE_INSTALL_PREFIX}" "$@"
CMAKE
chmod +x mock-bin/cmake
export PATH="${PWD}/mock-bin:${PATH}"
devkit_cmake_configure_package -S . -B build '-DCMAKE_INSTALL_RPATH=$ORIGIN' >actual
cat >expected <<EXPECTED
/tools/clang
Ninja
Release
${PREFIX}
-DCMAKE_PREFIX_PATH=${PREFIX}/lib/devkit
-DCMAKE_FIND_ROOT_PATH=${SYSROOT};${PREFIX}
-DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY
-DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY
-DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY
-DCMAKE_AR=/tools/llvm-ar
-DCMAKE_RANLIB=/tools/llvm-ranlib
-DCMAKE_NM=/tools/llvm-nm
-DCMAKE_BUILD_RPATH=${PREFIX}/lib/devkit/lib
-DCMAKE_INSTALL_RPATH_USE_LINK_PATH=OFF
-DCMAKE_C_COMPILER_TARGET=${SYSROOT_TRIPLET}
-DCMAKE_CXX_COMPILER_TARGET=${SYSROOT_TRIPLET}
-DCMAKE_ASM_COMPILER_TARGET=${SYSROOT_TRIPLET}
-DCMAKE_INSTALL_LIBDIR=lib/devkit/lib
-DCMAKE_INSTALL_LIBEXECDIR=lib/devkit/libexec
-DCMAKE_INSTALL_DATAROOTDIR=lib/devkit/share
-S
.
-B
build
-DCMAKE_INSTALL_RPATH=\$ORIGIN
EXPECTED
diff -u expected actual

DEVKIT_DESTDIR=/staging devkit_cmake_install build --component tools >actual
printf '%s\n' /staging --install build --component tools >expected
diff -u expected actual
