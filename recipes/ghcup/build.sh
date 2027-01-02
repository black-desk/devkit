#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install
mkdir -p "${DEVKIT_INSTALL_PREFIX}/bin" "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/ghcup"
install -m 0755 ghcup "${DEVKIT_INSTALL_PREFIX}/bin/ghcup"
install -m 0644 LICENSE.upstream "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/ghcup/LICENSE"
devkit_finish_install
