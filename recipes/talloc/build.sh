#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

# Waf lists GNU linker sentinel symbols in its local version-map section.
# LLD need not synthesize these unused symbols in a shared library.
export LDFLAGS="${LDFLAGS} -Wl,--undefined-version"
# Keep Python hash iteration deterministic across Waf invocations.
export PYTHONHASHSEED=1
python buildtools/bin/waf configure --prefix="${PREFIX}" \
  --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/talloc-${PKG_VERSION}" \
  --disable-python --without-gettext
python buildtools/bin/waf build -j"${CPU_COUNT}"
DESTDIR="${DEVKIT_DESTDIR}" python buildtools/bin/waf install
# Waf embeds the absolute installation libdir in libtalloc's RUNPATH.
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
