#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install
mkdir -p "${DEVKIT_INSTALL_PREFIX}/bin" "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/shellcheck"
install -m 0755 shellcheck "${DEVKIT_INSTALL_PREFIX}/bin/shellcheck"
install -m 0644 README.txt LICENSE.txt "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/shellcheck/"
devkit_finish_install
