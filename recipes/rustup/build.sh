#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

: "${RUSTUP_VERSION:?rattler-build must provide RUSTUP_VERSION}"

test -f "${SRC_DIR}/rustup-init"
chmod 0755 "${SRC_DIR}/rustup-init"
test -x "${SRC_DIR}/rustup-init"
test -f "${SRC_DIR}/rustup-source/LICENSE-APACHE"
test -f "${SRC_DIR}/rustup-source/LICENSE-MIT"

binary_dir="${DEVKIT_INSTALL_PREFIX}/lib/rustup/${RUSTUP_VERSION}"
license_dir="${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/rustup"
mkdir -p "${binary_dir}" "${license_dir}" "${DEVKIT_INSTALL_PREFIX}/bin"

# The official artifact behaves as rustup-init when invoked by that name and as
# the complete rustup manager when invoked as rustup.
install -m 0755 "${SRC_DIR}/rustup-init" "${binary_dir}/rustup-init"
# This is a channel-owned binary, so it finds the channel runtime itself.
# Downloaded toolchains remain upstream artifacts and are handled build-locally.
patchelf --set-rpath '$ORIGIN/../../devkit/lib' "${binary_dir}/rustup-init"
ln -s "../lib/rustup/${RUSTUP_VERSION}/rustup-init" "${DEVKIT_INSTALL_PREFIX}/bin/rustup"

install -m 0644 \
  "${SRC_DIR}/rustup-source/LICENSE-APACHE" \
  "${SRC_DIR}/rustup-source/LICENSE-MIT" \
  "${license_dir}/"
devkit_finish_install
