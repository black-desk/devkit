#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install
# luv consumes this compatibility layer as source. Preserve its c-api
# directory and let the consuming build compile the implementation.
mkdir -p "${DEVKIT_INSTALL_PREFIX}/lib/devkit/include/lua-compat-5.3-0.13"
cp -R c-api "${DEVKIT_INSTALL_PREFIX}/lib/devkit/include/lua-compat-5.3-0.13/"
devkit_finish_install
