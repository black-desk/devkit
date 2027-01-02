# CMake reads the compiler paths and flags from the environment when
# initializing a fresh build tree. Use its environment defaults for the
# generator, build type and install prefix too. Scope those defaults to this
# call so upstream build and test steps can configure their own trees.
#
# Use -D for cache settings such as the LLVM tools, RPATH and install
# directories. Keep CMAKE_PREFIX_PATH in the cache because CMake searches
# cache paths before environment paths. Recipe arguments come last so they
# can override the helper's cache defaults.
#
# TODO: Revisit the explicit CMAKE_BUILD_RPATH when CMake distinguishes
# compiler link directories from the dynamic loader's default search paths.
# The ABI probe records the -L directory from LDFLAGS as implicit, and
# CMake omits it from the automatic RUNPATH even though the loader needs it.
devkit_cmake_configure() {
  # Match the compiler target to the sysroot selected by clang-env.sh.
  ASM="${ASM:-${CC}}" \
    CMAKE_GENERATOR=Ninja CMAKE_BUILD_TYPE=Release CMAKE_INSTALL_PREFIX="${PREFIX}" \
    command cmake \
      -DCMAKE_PREFIX_PATH="${PREFIX}/lib/devkit" \
      -DCMAKE_FIND_ROOT_PATH="${SYSROOT};${PREFIX}" \
      -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY \
      -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY \
      -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY \
      -DCMAKE_AR="${AR}" \
      -DCMAKE_RANLIB="${RANLIB}" \
      -DCMAKE_NM="${NM}" \
      -DCMAKE_BUILD_RPATH="${PREFIX}/lib/devkit/lib" \
      -DCMAKE_INSTALL_RPATH_USE_LINK_PATH=OFF \
      -DCMAKE_C_COMPILER_TARGET="${SYSROOT_TRIPLET}" \
      -DCMAKE_CXX_COMPILER_TARGET="${SYSROOT_TRIPLET}" \
      -DCMAKE_ASM_COMPILER_TARGET="${SYSROOT_TRIPLET}" \
      "$@"
}

devkit_cmake_configure_package() {
  devkit_cmake_configure \
    -DCMAKE_INSTALL_LIBDIR=lib/devkit/lib \
    -DCMAKE_INSTALL_LIBEXECDIR=lib/devkit/libexec \
    -DCMAKE_INSTALL_DATAROOTDIR=lib/devkit/share \
    "$@"
}

devkit_cmake_install() {
  DESTDIR="${DEVKIT_DESTDIR:?}" command cmake --install "$@"
}
