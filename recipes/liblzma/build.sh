#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

# The closure builds skip the upstream suites; standalone builds run them by default.
case "${DEVKIT_RUN_TESTS:-1}" in
  0 | 1) ;;
  *)
    printf 'error: DEVKIT_RUN_TESTS must be 0 or 1\n' >&2
    exit 1
    ;;
esac
: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export PATH="${BUILD_PREFIX}/bin:${PATH}"
export CFLAGS="${DEVKIT_CLANG_FLAGS} -O2 -fPIC"
# clang.cfg already selects libc++ headers. Adding a second copy from the
# native host prefix breaks C wrapper include_next. Both prefixes select
# the same libc++ package from the completed input generation.
export CXXFLAGS="${CFLAGS}"
export CPPFLAGS="${DEVKIT_CLANG_FLAGS}"
export LDFLAGS="${DEVKIT_CLANG_FLAGS} -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib -Wl,-rpath,${PREFIX}/lib/devkit/lib"
export LDFLAGS="${LDFLAGS} -lgcc_s"
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/config.guess" build-aux/config.guess
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/config.sub" build-aux/config.sub
# Preserve conda-forge's default codec/filter/threading configuration.
./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" --includedir="${PREFIX}/lib/devkit/include/liblzma-${LIBRARY_VERSION}"
make -j"${CPU_COUNT}"
if [[ "${DEVKIT_RUN_TESTS:-1}" == 1 ]]; then
  make check
fi
# This seed dependency is the library; test the tools upstream but install
# only the library/development files in the channel package.
make -C src/liblzma install pkgconfigdir="${PREFIX}/lib/devkit/lib/pkgconfig"
rm -f "${PREFIX}/lib/devkit/lib/liblzma.la"
# Post-link exception: Autotools/Libtool does not expose separate build and install relative RUNPATH settings.
# TODO: replace with target-specific upstream install/relink support.
devkit-finalize-elf "${PREFIX}"
