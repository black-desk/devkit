#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
unset LD_LIBRARY_PATH LD_PRELOAD ICU_DATA
export CXXFLAGS="${CXXFLAGS} -std=c++17"
# ICU runs newly built tools through its upstream loader-environment wrappers.
# Keep build-tree library paths out of the exported linker configuration.
export LDFLAGS="${LDFLAGS} -lgcc_s"
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/config.guess" source/config.guess
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/config.sub" source/config.sub
cd source
# Rattler-build may export a nonexistent host-prefix interpreter. With the
# test-data patch, ordinary discovery is harmless and no Python is invoked.
unset PYTHON
# This configuration uses the release production data, with tests disabled;
# skip-disabled-test-data.patch prevents a Python-only test-data dependency.
# The recipe test runtime probe covers selected APIs, not the ICU suite.
ICU_CONFIG_CC=clang ICU_CONFIG_CXX=clang++ ICU_CONFIG_CPP='clang -E' \
  ICU_CONFIG_AR=llvm-ar ICU_CONFIG_RANLIB=llvm-ranlib \
  ICU_CONFIG_CFLAGS=-O2 ICU_CONFIG_CXXFLAGS='-O2 -std=c++17' \
  ICU_CONFIG_CPPFLAGS='' ICU_CONFIG_LDFLAGS='' \
  ICU_CONFIG_PREFIX_RELATIVE=../../../../.. \
  ./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" --includedir="${PREFIX}/lib/devkit/include/icu-${LIBRARY_VERSION}" --disable-samples --disable-extras \
  --disable-tests
# Data generation runs icupkg and pkgdata with the channel's libc++ runtime.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" make -j"${CPU_COUNT}"
# The data install target also runs the build-tree pkgdata against libc++.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" make DESTDIR="${DEVKIT_DESTDIR}" install ICU_CONFIG_BINDIR="${PREFIX}/lib/devkit/libexec/icu/bin" \
  pkglibdir="${PREFIX}/lib/devkit/lib/icu/${LIBRARY_VERSION}"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"

# ICU's administration executables are installed beside the private libdir.
for tool in escapesrc genccode gencmn gennorm2 gensprep icupkg; do
  patchelf --set-rpath '$ORIGIN/../lib' "${DEVKIT_INSTALL_PREFIX}/lib/devkit/sbin/${tool}"
done
devkit_finish_install
