#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

# The gnulib probe sees FLT_NORM_MAX in Clang's float.h, but the header lacks
# FLT_IS_IEC_60559. Enable gnulib's replacement so its tests see both macros.
# Require the declared PCRE2 so grep -P is available in the installed tool.
gl_cv_header_float_h_isoc23=no ./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" --enable-perl-regexp
make -j"${CPU_COUNT}"
# The upstream tests execute the build-tree grep linked to PCRE2.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" make -j"${CPU_COUNT}" check
# Leave the shared Info index to the installer that manages the environment.
make DESTDIR="${DEVKIT_DESTDIR}" install AM_UPDATE_INFO_DIR=no
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
