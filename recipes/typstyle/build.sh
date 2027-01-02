#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"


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
# vergen derives the build date from SOURCE_DATE_EPOCH when it is set, and
# rattler-build exports the current build time there. Pin it to the epoch the
# archive normalization uses, so the embedded build date is reproducible.
export SOURCE_DATE_EPOCH=315532800
# Use ThinLTO and cap Cargo concurrency to bound build memory use.
export CARGO_PROFILE_RELEASE_LTO=thin
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-2}"
mkdir -p "${RUSTUP_HOME}" "${CARGO_HOME}" "${CARGO_TARGET_DIR}" "${DEVKIT_INSTALL_PREFIX}/bin"
devkit_rustup toolchain install "${RUST_TOOLCHAIN}" --profile minimal --no-self-update
export RUSTC RUSTDOC
RUSTC="$(devkit_rustup which --toolchain "${RUST_TOOLCHAIN}" rustc)"
RUSTDOC="$(devkit_rustup which --toolchain "${RUST_TOOLCHAIN}" rustdoc)"
devkit_rustup run "${RUST_TOOLCHAIN}" cargo build --locked --release --package typstyle
install -m 0755 "${CARGO_TARGET_DIR}/release/typstyle" "${DEVKIT_INSTALL_PREFIX}/bin/typstyle"
mkdir -p "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/bash-completion/completions" \
	"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/fish/vendor_completions.d" "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/zsh/site-functions"
"${DEVKIT_INSTALL_PREFIX}/bin/typstyle" completions bash >"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/bash-completion/completions/typstyle"
"${DEVKIT_INSTALL_PREFIX}/bin/typstyle" completions fish >"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/fish/vendor_completions.d/typstyle.fish"
"${DEVKIT_INSTALL_PREFIX}/bin/typstyle" completions zsh >"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/zsh/site-functions/_typstyle"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
