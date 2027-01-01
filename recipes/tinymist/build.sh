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
devkit_rustup run "${RUST_TOOLCHAIN}" cargo build --locked --release --package tinymist-cli
install -m 0755 "${CARGO_TARGET_DIR}/release/tinymist" "${DEVKIT_INSTALL_PREFIX}/bin/tinymist"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
