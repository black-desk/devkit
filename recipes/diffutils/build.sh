#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

# Use the packaged stack-overflow handler. The configure probe can fall back
# to a bundled copy, so confirm the linked executable uses the shared library.
# Clang's float.h has FLT_NORM_MAX but lacks the C23 FLT_IS_IEC_60559 macros
# which gnulib's tests expect. Select gnulib's replacement header.
# Record pr by name so diff -l can find it in the installed environment.
CPPFLAGS="${CPPFLAGS} -I${PREFIX}/lib/devkit/include/libsigsegv-2.16" \
  gl_cv_header_float_h_isoc23=no ac_cv_path_PR_PROGRAM=pr \
  ./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" --with-libsigsegv
make -j"${CPU_COUNT}"
"${READELF}" -d src/diff | grep -F '[libsigsegv.so.2]'
# The build-tree comparison tools link to the channel's libsigsegv.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" make -j"${CPU_COUNT}" check
# Conda environments can share this Info directory across packages.
make DESTDIR="${DEVKIT_DESTDIR}" install AM_UPDATE_INFO_DIR=no
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
