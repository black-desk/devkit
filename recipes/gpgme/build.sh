#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

# The bundled Autoconf macro expects a bare executable path and looks for
# lib/pkgconfig relative to its bin directory. Give it that layout in the work tree.
gpgrt_prefix="${PWD}/gpgrt-tools"
install -d -m 0755 "${gpgrt_prefix}/bin"
ln -s "${PREFIX}/lib/devkit/libexec/libgpg-error/bin/gpgrt-config" "${gpgrt_prefix}/bin/gpgrt-config"
ln -s "${PREFIX}/lib/devkit/lib" "${gpgrt_prefix}/lib"
export GPGRT_CONFIG="${gpgrt_prefix}/bin/gpgrt-config"
# Build the C binding and disable integration tests that invoke GnuPG
# programs such as gpg and gpgsm, which are outside this build environment.
./configure --prefix="${PREFIX}" --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/gpgme-1.24.2" --datarootdir="${PREFIX}/lib/devkit/share" --disable-static --enable-languages=cl --disable-gpg-test --disable-gpgsm-test --disable-gpgconf-test --disable-g13-test
make -j"${CPU_COUNT}"
make DESTDIR="${DEVKIT_DESTDIR}" install bindir="${PREFIX}/lib/devkit/libexec/gpgme/bin"
# New GPGME defaults to gpgrt-config; GMime 3.2 still uses this generated
# compatibility helper. Install it through its upstream target off PATH.
make -C src DESTDIR="${DEVKIT_DESTDIR}" install-binSCRIPTS bin_SCRIPTS=gpgme-config \
  bindir="${PREFIX}/lib/devkit/libexec/gpgme/bin"

devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"

# The private tools use libgpgme and its channel dependencies.
for helper in gpgme-json gpgme-tool; do
  patchelf --set-rpath '$ORIGIN/../../../lib' "${DEVKIT_INSTALL_PREFIX}/lib/devkit/libexec/gpgme/bin/${helper}"
done
devkit_finish_install
