#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
# The shared build already populated this tree. Each output's build.files
# selects its own component files from the explicit package list.
DEVKIT_INSTALL_PREFIX="${SRC_DIR}/devkit-clang-tools-install"
devkit_finish_install
