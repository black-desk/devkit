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
for directory in build-aux libcharset/build-aux; do
  cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/config.guess" "${directory}/config.guess"
  cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/config.sub" "${directory}/config.sub"
done
./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" --enable-static --disable-rpath \
  --enable-extra-encodings
make -j"${CPU_COUNT}"
if [[ "${DEVKIT_RUN_TESTS:-1}" == 1 ]]; then
  make check
fi
# Match conda-forge's library package: retain all encodings and static libraries,
# install library headers only, without the separately licensed CLI/docs.
make install-lib libdir="${PREFIX}/lib/devkit/lib" includedir="${PREFIX}/lib/devkit/include/libiconv-1.18"
make -C libcharset install-lib libdir="${PREFIX}/lib/devkit/lib" \
  includedir="${PREFIX}/lib/devkit/include/libiconv-1.18"
# Post-link exception: Libtool installs both libiconv and libcharset; shared dependencies require install-time path rewriting.
# TODO: replace with target-specific upstream install/relink support.
devkit-finalize-elf "${PREFIX}"
