#!/usr/bin/env bash
set -euxo pipefail

# Bootstrap skips suites in dirty/result; standalone builds run them by default.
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

# The bootstrap closure builds with clang-minimal, a content package under
# libexec; only the seed installs its compiler into bin/.
if [[ "${SYSROOT_TRIPLET:-}" == x86_64-conda-linux-gnu ]]; then
  DEVKIT_TOOLCHAIN="${BUILD_PREFIX}/bin"
  DEVKIT_CLANG_CFG="${BUILD_PREFIX}/lib/devkit/share/devkit/clang.cfg"
else
  DEVKIT_TOOLCHAIN="${BUILD_PREFIX}/lib/devkit/libexec/clang-minimal/bin"
  DEVKIT_CLANG_CFG="${DEVKIT_TOOLCHAIN}/../share/devkit/clang.cfg"
fi
export CC="${DEVKIT_TOOLCHAIN}/clang"
export CXX="${DEVKIT_TOOLCHAIN}/clang++"
if [[ "${SYSROOT_TRIPLET:-}" == x86_64-conda-linux-gnu ]]; then
  # Prepare the fresh seed build environment with unversioned driver names.
  ln -sfn clang-23 "${BUILD_PREFIX}/bin/clang"
  ln -sfn clang++-23 "${BUILD_PREFIX}/bin/clang++"
  DEVKIT_FLAGS="--start-no-unused-arguments --no-default-config --sysroot=${SYSROOT} --gcc-install-dir=${BUILD_PREFIX}/lib/gcc/x86_64-conda-linux-gnu/16.2.0 --rtlib=compiler-rt --unwindlib=none --end-no-unused-arguments"
else
  DEVKIT_FLAGS="--no-default-config --config=${DEVKIT_CLANG_CFG}"
fi
export AR="${DEVKIT_TOOLCHAIN}/llvm-ar"
export RANLIB="${DEVKIT_TOOLCHAIN}/llvm-ranlib"
export NM="${DEVKIT_TOOLCHAIN}/llvm-nm"
export STRIP="${DEVKIT_TOOLCHAIN}/llvm-strip"
export OBJCOPY="${DEVKIT_TOOLCHAIN}/llvm-objcopy"
export OBJDUMP="${DEVKIT_TOOLCHAIN}/llvm-objdump"
export READELF="${DEVKIT_TOOLCHAIN}/llvm-readelf"
export LD="${DEVKIT_TOOLCHAIN}/ld.lld"
export PATH="${DEVKIT_TOOLCHAIN}:${BUILD_PREFIX}/bin:${PATH}"
export CFLAGS="${DEVKIT_FLAGS} -O2 -fPIC"
if [[ "${SYSROOT_TRIPLET:-}" == x86_64-conda-linux-gnu ]]; then
  export CXXFLAGS="${CFLAGS} --start-no-unused-arguments -stdlib=libc++ -nostdinc++ -isystem ${PREFIX}/lib/devkit/include/libcxx-23.1.3/c++/v1 --end-no-unused-arguments"
else
  # clang.cfg already selects libc++ headers. Adding a second copy from the
  # native host prefix breaks C wrapper include_next. Both prefixes select
  # the same libc++ package from the completed input generation.
  export CXXFLAGS="${CFLAGS}"
fi
export CPPFLAGS="${DEVKIT_FLAGS}"
export LDFLAGS="${DEVKIT_FLAGS} --ld-path=${DEVKIT_TOOLCHAIN}/ld.lld -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib -Wl,-rpath,${PREFIX}/lib/devkit/lib"
test -d "${SYSROOT}"
test -x "${CC}"
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/"config.* build-aux/
export CPP="${CC} -E"
export CPPFLAGS="${CPPFLAGS} -I${PREFIX}/lib/devkit/include/libiconv-1.18 -I${PREFIX}/lib/devkit/include/ncurses-6.6"
export CXXFLAGS="${CXXFLAGS} -I${PREFIX}/lib/devkit/include/libiconv-1.18"
export LDFLAGS="${LDFLAGS} -lgcc_s -Wl,-rpath,${SRC_DIR}/gettext-tools/src/.libs -Wl,-rpath,${SRC_DIR}/gettext-runtime/intl/.libs -Wl,-rpath,${SRC_DIR}/gettext-runtime/libasprintf/.libs -Wl,-rpath,${SRC_DIR}/libtextstyle/lib/.libs"
# Match conda-forge 0.25.1's native tool/library feature configuration.
# Release scripts and parsers are pre-generated; no autoreconf is required.
./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" --includedir="${PREFIX}/lib/devkit/include/gettext-${LIBRARY_VERSION}" \
  --with-libiconv-prefix="${PREFIX}/lib/devkit" --disable-static --disable-csharp \
  --disable-dependency-tracking --disable-java --disable-native-java \
  --disable-openmp --enable-fast-install --without-emacs
make -j"${CPU_COUNT}" AM_LDFLAGS=-no-install
# The build already embeds build-tree RUNPATH. Do not propagate the Libtool-only
# option into autopoint's generated ordinary C example through MAKEFLAGS.
if [[ "${DEVKIT_RUN_TESTS:-1}" == 1 ]]; then
  make check
fi
make install pkgconfigdir="${PREFIX}/lib/devkit/lib/pkgconfig" AM_LDFLAGS=-no-install
rm -f "${PREFIX}/lib/devkit/share/info/dir"
find "${PREFIX}" -name '*.la' -delete
# Post-link exception: Libtool -no-install is needed by in-tree tools; installed gettext/libtextstyle programs retain build-tree paths.
# TODO: replace with target-specific upstream install/relink support.
python3 "${SRC_DIR}/devkit-build/finalize-elf.py" "${PREFIX}"

# Seed tools retain public-library RPATH. Only dirty supplies runtime SONAME
# aliases for them; result/selfhost install exclusively in the private libdir.
if [[ "${SYSROOT_TRIPLET:-}" == x86_64-conda-linux-gnu ]]; then
  for library in "${PREFIX}/lib/devkit/lib/"libasprintf.so.* "${PREFIX}/lib/devkit/lib/"libgettextpo.so.* "${PREFIX}/lib/devkit/lib/"libtextstyle.so.* "${PREFIX}/lib/devkit/lib/"libgettextlib.so.* "${PREFIX}/lib/devkit/lib/"libgettextsrc.so.* "${PREFIX}/lib/devkit/lib/"libgettextlib-0.25.1.so.* "${PREFIX}/lib/devkit/lib/"libgettextsrc-0.25.1.so.*; do
    [[ -f "${library}" ]] || continue
    soname="$(readelf -d "${library}" | sed -n 's/.*(SONAME).*\[\(.*\)\].*/\1/p')"
    [[ -n "${soname}" && "${soname}" != */* ]] || continue
    ln -sfn "devkit/lib/${soname}" "${PREFIX}/lib/${soname}"
  done
fi
