# CMake reads the compiler paths and flags from the environment when
# initializing a fresh build tree. Use its environment defaults for the
# generator, build type and install prefix too. Scope those defaults to this
# call so upstream build and test steps can configure their own trees.
#
# Use -D for cache settings such as the LLVM tools, RPATH and install
# directories. Keep CMAKE_PREFIX_PATH in the cache because CMake searches
# cache paths before environment paths. Recipe arguments come last so they
# can override the helper's cache defaults.
devkit_cmake_configure() {
  # Runtime builds opt in to an explicit target for compiler probes.
  local -a target_args=()
  if [[ -n "${DEVKIT_CMAKE_TARGET:-}" ]]; then
    target_args=(
      "-DCMAKE_C_COMPILER_TARGET=${DEVKIT_CMAKE_TARGET}"
      "-DCMAKE_CXX_COMPILER_TARGET=${DEVKIT_CMAKE_TARGET}"
      "-DCMAKE_ASM_COMPILER_TARGET=${DEVKIT_CMAKE_TARGET}"
    )
  fi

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
      "${target_args[@]}" \
      "$@"
}

devkit_cmake_configure_package() {
  devkit_cmake_configure \
    -DCMAKE_INSTALL_LIBDIR=lib/devkit/lib \
    -DCMAKE_INSTALL_LIBEXECDIR=lib/devkit/libexec \
    -DCMAKE_INSTALL_DATAROOTDIR=lib/devkit/share \
    "$@"
}
