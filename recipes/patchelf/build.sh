set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"

./configure --prefix="${PREFIX}" --docdir="${PREFIX}/lib/devkit/share/doc/patchelf"
make -j"${CPU_COUNT}"
# Several test fixtures must start without an RPATH.
# The build-tree binary needs the channel's libc++, libc++abi and libgcc_s.
# clang.cfg pins LLD, so -fuse-ld probes would all test the same linker.
PROPERTY_TEST_LINKERS= \
  LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}" \
  make check
make DESTDIR="${DEVKIT_DESTDIR}" install
# Drop the completion tree installed outside the channel's private data directory.
rm -rf "${DEVKIT_INSTALL_PREFIX}/share/zsh"
# This recipe is built before devkit-finalize-elf exists, so the installed
# binary gets its relocatable RUNPATH from the just-built patchelf itself.
# The build-tree copy still loads libc++, libc++abi and libgcc_s from the
# prefix. It rewrites a separate file because a running binary cannot rewrite
# itself.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" ./src/patchelf \
  --set-rpath '$ORIGIN/../lib/devkit/lib' "${DEVKIT_INSTALL_PREFIX}/bin/patchelf"
devkit_finish_install
