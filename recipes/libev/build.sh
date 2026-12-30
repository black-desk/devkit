#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export LDFLAGS="${LDFLAGS} -Wl,-rpath,${PREFIX}/lib/devkit/lib"
./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" --includedir="${PREFIX}/lib/devkit/include/libev-${LIBRARY_VERSION}"
make -j"${CPU_COUNT}"
make check
make install pkgconfigdir="${PREFIX}/lib/devkit/lib/pkgconfig"
# All three headers, including the compatibility interface, stay version-isolated.
# Post-link exception: Libtool supplies install-directory paths when linking/installing its library; no separate install RUNPATH setting is exposed.
# TODO: replace with target-specific upstream install/relink support.
devkit-finalize-elf "${PREFIX}"
