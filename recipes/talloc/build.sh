#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
export LDFLAGS="${LDFLAGS} -Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib"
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
python buildtools/bin/waf install

# Post-link exception: upstream Libtool/Waf embeds its configured installation
# directory and offers no per-target relative install RUNPATH interface.
# TODO: upstream separate build/install RUNPATH support.
devkit-finalize-elf "${PREFIX}"
