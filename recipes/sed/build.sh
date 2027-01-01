#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

# In-place edits omit ACL and SELinux preservation until those libraries
# are packaged in the channel.
./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" --disable-acl --without-selinux
make -j"${CPU_COUNT}"
make -j"${CPU_COUNT}" check
# Leave the shared Info index to the installer that manages the environment.
make install AM_UPDATE_INFO_DIR=no
devkit-finalize-elf "${PREFIX}"
