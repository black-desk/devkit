#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install
mkdir -p "${DEVKIT_INSTALL_PREFIX}/bin" "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/man/man1"
install -m 0755 bin/pandoc "${DEVKIT_INSTALL_PREFIX}/bin/pandoc"
cp -a share/man/man1/. "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/man/man1/"
# The upstream executable also provides these modes based on argv[0].
ln -s pandoc "${DEVKIT_INSTALL_PREFIX}/bin/pandoc-server"
ln -s pandoc "${DEVKIT_INSTALL_PREFIX}/bin/pandoc-lua"
devkit_finish_install
