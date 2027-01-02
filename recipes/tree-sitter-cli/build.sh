#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"

export CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER="${CC}"
export RUSTFLAGS="-C link-arg=--no-default-config -C link-arg=--config=${BUILD_PREFIX}/lib/devkit/share/devkit/clang.cfg -C link-arg=-L${PREFIX}/lib/devkit/lib -C link-arg=-Wl,-rpath-link,${PREFIX}/lib/devkit/lib"
# Only upstream rustup/toolchain subprocesses receive this preload.
# Installed channel applications use their own RUNPATH.
devkit_rustup() {
  env -u LD_LIBRARY_PATH LD_PRELOAD="${BUILD_PREFIX}/lib/devkit/lib/libgcc_s.so.1" \
    "${BUILD_PREFIX}/bin/rustup" "$@"
}

test -x "${BUILD_PREFIX}/bin/rustup"
test -f "${BUILD_PREFIX}/lib/devkit/share/rust-toolchain/version"

RUST_TOOLCHAIN="$(cat "${BUILD_PREFIX}/lib/devkit/share/rust-toolchain/version")"
test "${RUST_TOOLCHAIN}" = 1.98.1

export RUSTUP_HOME="${SRC_DIR}/.rustup"
export CARGO_HOME="${SRC_DIR}/.cargo"
export CARGO_TARGET_DIR="${SRC_DIR}/target"
export GIT_CEILING_DIRECTORIES="$(dirname "${SRC_DIR}")"
# Default to two concurrent Cargo jobs to bound build memory use.
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-2}"
# The embedded QuickJS runtime generates its bindings with channel libclang.
export LIBCLANG_PATH="${BUILD_PREFIX}/lib/devkit/lib"
export BINDGEN_EXTRA_CLANG_ARGS="${CPPFLAGS}"

mkdir -p \
  "${RUSTUP_HOME}" \
  "${CARGO_HOME}" \
  "${CARGO_TARGET_DIR}" \
  "${DEVKIT_INSTALL_PREFIX}/bin" \
  "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/bash-completion/completions" \
  "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/fish/vendor_completions.d" \
  "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/zsh/site-functions"

devkit_rustup toolchain install "${RUST_TOOLCHAIN}" \
  --profile minimal \
  --no-self-update

# Cargo must not depend on rustup shims installed on the build host.
export RUSTC="$(devkit_rustup which --toolchain "${RUST_TOOLCHAIN}" rustc)"
export RUSTDOC="$(devkit_rustup which --toolchain "${RUST_TOOLCHAIN}" rustdoc)"

# Keep upstream's default embedded JavaScript runtime feature so users can
# generate with --js-runtime native. Cargo builds the matching C runtime too.
devkit_rustup run "${RUST_TOOLCHAIN}" cargo build \
  --locked --release --package tree-sitter-cli --bin tree-sitter

install -m 0755 "${CARGO_TARGET_DIR}/release/tree-sitter" "${DEVKIT_INSTALL_PREFIX}/bin/tree-sitter"
"${DEVKIT_INSTALL_PREFIX}/bin/tree-sitter" complete --shell bash >"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/bash-completion/completions/tree-sitter"
"${DEVKIT_INSTALL_PREFIX}/bin/tree-sitter" complete --shell fish >"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/fish/vendor_completions.d/tree-sitter.fish"
"${DEVKIT_INSTALL_PREFIX}/bin/tree-sitter" complete --shell zsh >"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/zsh/site-functions/_tree-sitter"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
