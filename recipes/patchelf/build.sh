set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"

./configure --prefix="${PREFIX}" --docdir="${PREFIX}/lib/devkit/share/doc/patchelf"
make -j"${CPU_COUNT}"
# Several test fixtures must start without an RPATH.
# The build-tree binary has no RUNPATH; the tests find libc++ in the prefix.
# clang.cfg pins LLD, so -fuse-ld probes would all test the same linker.
PROPERTY_TEST_LINKERS= \
  LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}" \
  make check
make install
# Drop the completion tree installed outside the channel's private data directory.
rm -rf "${PREFIX}/share/zsh"
# This recipe is built before devkit-finalize-elf exists, so the installed
# binary gets its relocatable RUNPATH from the just-built patchelf itself.
# The build-tree copy still needs the prefix on the loader path, and it is a
# different file from the one it rewrites, which a running binary cannot be.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" ./src/patchelf \
  --set-rpath '$ORIGIN/../lib/devkit/lib' "${PREFIX}/bin/patchelf"
