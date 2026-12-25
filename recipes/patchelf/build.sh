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
if [[ "${SYSROOT_TRIPLET:-}" == x86_64-conda-linux-gnu ]]; then
  ln -sfn clang-23 "${BUILD_PREFIX}/bin/clang"
  ln -sfn clang++-23 "${BUILD_PREFIX}/bin/clang++"
  DEVKIT_FLAGS="--start-no-unused-arguments --no-default-config --sysroot=${SYSROOT} --gcc-install-dir=${BUILD_PREFIX}/lib/gcc/x86_64-conda-linux-gnu/16.2.0 --rtlib=compiler-rt --unwindlib=none --end-no-unused-arguments"
else
  DEVKIT_FLAGS="--no-default-config --config=${BUILD_PREFIX}/lib/devkit/share/devkit/clang.cfg"
fi
export AR="${BUILD_PREFIX}/bin/llvm-ar"
export RANLIB="${BUILD_PREFIX}/bin/llvm-ranlib"
export NM="${BUILD_PREFIX}/bin/llvm-nm"
export STRIP="${BUILD_PREFIX}/bin/llvm-strip"
export OBJCOPY="${BUILD_PREFIX}/bin/llvm-objcopy"
export OBJDUMP="${BUILD_PREFIX}/bin/llvm-objdump"
export LD="${BUILD_PREFIX}/bin/ld.lld"
export PATH="${BUILD_PREFIX}/bin:${PATH}"
export CFLAGS="${DEVKIT_FLAGS} -O2 -fPIC"
if [[ "${SYSROOT_TRIPLET:-}" == x86_64-conda-linux-gnu ]]; then
  export CXXFLAGS="${CFLAGS} --start-no-unused-arguments -stdlib=libc++ -nostdinc++ -isystem ${PREFIX}/lib/devkit/include/libcxx-23.1.3/c++/v1 --end-no-unused-arguments"
else
  export CXXFLAGS="${CFLAGS}"
fi
export CPPFLAGS="${DEVKIT_FLAGS}"
# The unwinder is the closure's llvm-libgcc, as in cmake; the seed flags above
# select none. No rpath here: the test fixtures link with LDFLAGS too, and
# several tests require a fixture without one. The installed binary gets its
# relocatable RUNPATH below, from the just-built patchelf itself, because this
# recipe is built before devkit-finalize-elf exists.
export LDFLAGS="${DEVKIT_FLAGS} --ld-path=${BUILD_PREFIX}/bin/ld.lld -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib"
test -d "${SYSROOT}"
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/"config.* .

# patchelf's test fixtures link with the bare compiler, without CFLAGS or
# LDFLAGS: the driver's default linker lookup then finds the GNU
# x86_64-conda-linux-gnu-ld of the Pixi environment before ld.lld, and the
# link has no sysroot. The compiler names carry the flags instead; the main
# build adds them again, which is harmless.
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
