set -euxo pipefail
case "${DEVKIT_RUN_TESTS:-1}" in
  0 | 1) ;;
  *)
    printf 'error: DEVKIT_RUN_TESTS must be 0 or 1\n' >&2
    exit 1
    ;;
esac
: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export SYSROOT="${BUILD_PREFIX}/${SYSROOT_TRIPLET:-x86_64-pc-linux-gnu}/sysroot"
export CC="${BUILD_PREFIX}/bin/clang"
export CXX="${BUILD_PREFIX}/bin/clang++"
DEVKIT_FLAGS="--no-default-config --config=${BUILD_PREFIX}/lib/devkit/share/devkit/clang.cfg"
export AR="${BUILD_PREFIX}/bin/llvm-ar"
export RANLIB="${BUILD_PREFIX}/bin/llvm-ranlib"
export NM="${BUILD_PREFIX}/bin/llvm-nm"
export STRIP="${BUILD_PREFIX}/bin/llvm-strip"
export OBJCOPY="${BUILD_PREFIX}/bin/llvm-objcopy"
export OBJDUMP="${BUILD_PREFIX}/bin/llvm-objdump"
export LD="${BUILD_PREFIX}/bin/ld.lld"
export PATH="${BUILD_PREFIX}/bin:${PATH}"
export CFLAGS="${DEVKIT_FLAGS} -O2 -fPIC"
export CXXFLAGS="${CFLAGS}"
export CPPFLAGS="${DEVKIT_FLAGS}"
# The unwinder comes from the closure's llvm-libgcc. Several tests require a
# fixture without an rpath, so set the installed binary's relocatable RUNPATH
# below with the newly built patchelf. The finalizer depends on patchelf.
export LDFLAGS="${DEVKIT_FLAGS} --ld-path=${BUILD_PREFIX}/bin/ld.lld -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib"
test -d "${SYSROOT}"
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/"config.* .

# Test fixtures invoke CC or CXX directly, so include the selected sysroot
# configuration and LLD in those commands.
link_flags="--start-no-unused-arguments --ld-path=${BUILD_PREFIX}/bin/ld.lld -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib --end-no-unused-arguments"
export CC="${CC} ${DEVKIT_FLAGS} ${link_flags}"
export CXX="${CXX} ${DEVKIT_FLAGS} ${link_flags}"

./configure --prefix="${PREFIX}" --docdir="${PREFIX}/lib/devkit/share/doc/patchelf"
# Only the C++ program needs the unwinder; the C test fixtures link with the
# plain LDFLAGS and several of them inspect their own DT_NEEDED lists.
make -C src -j"${CPU_COUNT}" LDFLAGS="${LDFLAGS} -lgcc_s"
make -j"${CPU_COUNT}"
if [[ "${DEVKIT_RUN_TESTS:-1}" == 1 ]]; then
  # The build-tree binary has no RUNPATH; the tests find libc++ in the prefix.
  # Three tests assume the section layout of GNU ld or the leniency of GNU
  # objcopy and fail with lld and llvm-objcopy: contiguous-note-sections
  # (lld places the note sections apart, so patchelf cannot normalize the
  # PT_NOTE segment), build-resolution-cache-stale (llvm-objcopy refuses a
  # one-byte .note.nixos.ldcache section) and shared-rpath (its check for
  # leftover taint depends on the GNU layout). Everything else passes; the
  # run fails unless exactly those three fail.
  LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}" \
    make check || true
  failed="$(grep -E '^FAIL: ' tests/test-suite.log | sed 's/^FAIL: //' | sort)"
  expected="$(printf '%s\n' build-resolution-cache-stale.sh contiguous-note-sections.sh shared-rpath.sh | sort)"
  if [[ "$failed" != "$expected" ]]; then
    cat tests/test-suite.log
    exit 1
  fi
fi
make install
rm -rf "${PREFIX}/share/zsh"
# This recipe is built before devkit-finalize-elf exists, so the installed
# binary gets its relocatable RUNPATH from the just-built patchelf itself.
# The build-tree copy still needs the prefix on the loader path, and it is a
# different file from the one it rewrites, which a running binary cannot be.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" ./src/patchelf \
  --set-rpath '$ORIGIN:$ORIGIN/../lib/devkit/lib' "${PREFIX}/bin/patchelf"
