#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

# Configure calls xapian-config, which the channel installs off PATH.
export XAPIAN_CONFIG="${PREFIX}/lib/devkit/libexec/xapian/bin/xapian-config"
# Configure runs probes linked to the channel's libxapian and libgmime.
# The finalizer supplies the installed RUNPATHs.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" ./configure --prefix="${PREFIX}" --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/notmuch-${PKG_VERSION}" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --mandir="${PREFIX}/lib/devkit/share/man" \
  --infodir="${PREFIX}/lib/devkit/share/info" \
  --without-emacs --without-ruby --without-docs --without-rpath
# The CLI and shared C API are the package interface. lieer builds matching
# Python CFFI bindings in its own locked tool environment.
make -j"${CPU_COUNT}" notmuch-shared
make DESTDIR="${DEVKIT_DESTDIR}" install-lib
install -Dm755 notmuch-shared "${DEVKIT_INSTALL_PREFIX}/bin/notmuch"

devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
