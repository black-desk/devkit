#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"
# Use the channel OpenSSL for openssl-sys. Pin both the versioned headers
# and library directory to the same installation.
export OPENSSL_NO_VENDOR=1
export OPENSSL_INCLUDE_DIR="${PREFIX}/lib/devkit/include/openssl-3.5.9"
export OPENSSL_LIB_DIR="${PREFIX}/lib/devkit/lib"
export OPENSSL_DYNAMIC=1

export CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER="${CC}"
export RUSTFLAGS="-C link-arg=--no-default-config -C link-arg=--config=${BUILD_PREFIX}/lib/devkit/share/devkit/clang.cfg -C link-arg=-L${PREFIX}/lib/devkit/lib -C link-arg=-Wl,-rpath-link,${PREFIX}/lib/devkit/lib"
devkit_rustup() {
	env -u LD_LIBRARY_PATH LD_PRELOAD="${BUILD_PREFIX}/lib/devkit/lib/libgcc_s.so.1" \
		"${BUILD_PREFIX}/bin/rustup" "$@"
}

RUST_TOOLCHAIN="$(cat "${BUILD_PREFIX}/lib/devkit/share/rust-toolchain/version")"
test "${RUST_TOOLCHAIN}" = 1.98.1
export RUSTUP_HOME="${SRC_DIR}/.rustup"
export CARGO_HOME="${SRC_DIR}/.cargo"
export CARGO_TARGET_DIR="${SRC_DIR}/target"
GIT_CEILING_DIRECTORIES="$(dirname "${SRC_DIR}")"
export GIT_CEILING_DIRECTORIES
# Use ThinLTO and cap Cargo concurrency to bound build memory use.
export CARGO_PROFILE_RELEASE_LTO=thin
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-2}"
# Have typst-cli's build script generate the manual pages for installation.
export GEN_ARTIFACTS="${SRC_DIR}/cli-artifacts"

mkdir -p "${RUSTUP_HOME}" "${CARGO_HOME}" "${CARGO_TARGET_DIR}" \
	"${DEVKIT_INSTALL_PREFIX}/bin" "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/man/man1" \
	"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/bash-completion/completions" \
	"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/fish/vendor_completions.d" \
	"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/zsh/site-functions" \
	"${DEVKIT_INSTALL_PREFIX}/etc/conda/env_vars.d"
devkit_rustup toolchain install "${RUST_TOOLCHAIN}" --profile minimal --no-self-update
RUSTC="$(devkit_rustup which --toolchain "${RUST_TOOLCHAIN}" rustc)"
RUSTDOC="$(devkit_rustup which --toolchain "${RUST_TOOLCHAIN}" rustdoc)"
export RUSTC RUSTDOC
devkit_rustup run "${RUST_TOOLCHAIN}" cargo build --locked --release --package typst-cli

install -m 0755 "${CARGO_TARGET_DIR}/release/typst" "${DEVKIT_INSTALL_PREFIX}/bin/typst"
install -m 0644 "${GEN_ARTIFACTS}/"*.1 "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/man/man1/"
"${DEVKIT_INSTALL_PREFIX}/bin/typst" completions bash >"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/bash-completion/completions/typst"
"${DEVKIT_INSTALL_PREFIX}/bin/typst" completions fish >"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/fish/vendor_completions.d/typst.fish"
"${DEVKIT_INSTALL_PREFIX}/bin/typst" completions zsh >"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/zsh/site-functions/_typst"
# Expose the channel's local package and font directories through Conda's
# environment-variable metadata.
cat >"${DEVKIT_INSTALL_PREFIX}/etc/conda/env_vars.d/typst.json" <<EOF
{"TYPST_PACKAGE_PATH": "${PREFIX}/lib/devkit/share/typst/packages", "TYPST_FONT_PATHS": "${PREFIX}/lib/devkit/share/fonts"}
EOF
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
