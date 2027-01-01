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

mkdir -p \
  "${RUSTUP_HOME}" \
  "${CARGO_HOME}" \
  "${CARGO_TARGET_DIR}" \
  "${DEVKIT_INSTALL_PREFIX}/bin" \
  "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/bash-completion/completions" \
  "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/fish/vendor_completions.d" \
  "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/man/man1" \
  "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/zsh/site-functions"

devkit_rustup toolchain install "${RUST_TOOLCHAIN}" \
  --profile minimal \
  --no-self-update

# Cargo must not depend on rustup shims installed on the build host.
export RUSTC="$(devkit_rustup which --toolchain "${RUST_TOOLCHAIN}" rustc)"
export RUSTDOC="$(devkit_rustup which --toolchain "${RUST_TOOLCHAIN}" rustdoc)"

devkit_rustup run "${RUST_TOOLCHAIN}" cargo build \
  --locked \
  --release

binary="${CARGO_TARGET_DIR}/release/fd"
test -x "${binary}"
install -m 0755 "${binary}" "${DEVKIT_INSTALL_PREFIX}/bin/fd"

"${DEVKIT_INSTALL_PREFIX}/bin/fd" --gen-completions bash >"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/bash-completion/completions/fd"
"${DEVKIT_INSTALL_PREFIX}/bin/fd" --gen-completions fish >"${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/fish/vendor_completions.d/fd.fish"
install -m 0644 contrib/completion/_fd "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/zsh/site-functions/_fd"
install -m 0644 doc/fd.1 "${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/man/man1/fd.1"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
