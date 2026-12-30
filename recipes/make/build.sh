#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

case "${DEVKIT_RUN_TESTS:-1}" in
  0 | 1) ;;
  *)
    printf 'error: DEVKIT_RUN_TESTS must be 0 or 1\n' >&2
    exit 1
    ;;
esac

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
./configure \
  --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/make-${LIBRARY_VERSION}" \
  --disable-dependency-tracking

# GNU Make's source tree can bootstrap itself without an existing make.
bash build.sh
if [[ "${DEVKIT_RUN_TESTS:-1}" == 1 ]]; then
  ./make check
fi
# Use the bootstrap binary to rebuild make with the final relative
# RUNPATH. Move it aside so make's target is rebuilt with these flags.
# Make expands $$ once, and shell quotes preserve the literal loader token.
mv make bootstrap-make
./bootstrap-make -j"${CPU_COUNT}" LDFLAGS="${LDFLAGS} -Wl,--enable-new-dtags,-rpath,'\$\$ORIGIN/../lib/devkit/lib'"
./make install

# The supported includedir option already installs this package's only development
# interface, gnumake.h, at its final isolated path. No post-install moves needed.
