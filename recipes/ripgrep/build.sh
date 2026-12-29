#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export PATH="${BUILD_PREFIX}/bin:${PATH}"
export CFLAGS="${DEVKIT_CLANG_FLAGS} -O2 -fPIC"
export CXXFLAGS="${CFLAGS}"
export CPPFLAGS="${DEVKIT_CLANG_FLAGS}"
export LDFLAGS="${DEVKIT_CLANG_FLAGS} -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib -Wl,-rpath,${PREFIX}/lib/devkit/lib"

export CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER="${CC}"
export RUSTFLAGS="-C link-arg=--no-default-config -C link-arg=--config=${DEVKIT_CLANG_CONFIG} -C link-arg=-L${PREFIX}/lib/devkit/lib -C link-arg=-Wl,-rpath-link,${PREFIX}/lib/devkit/lib -C link-arg=-Wl,--enable-new-dtags,-rpath,\$ORIGIN/../lib/devkit/lib"
# Only upstream rustup/toolchain subprocesses receive this preload.
# Installed channel applications use their linked RUNPATH instead.
devkit_rustup() {
  env -u LD_LIBRARY_PATH LD_PRELOAD="${BUILD_PREFIX}/lib/devkit/lib/libgcc_s.so.1" \
    "${BUILD_PREFIX}/bin/rustup" "$@"
}

# Require the channel PCRE2 probe before Cargo so its binding cannot silently
# fall back to building a second, bundled copy.
export PKG_CONFIG="${BUILD_PREFIX}/bin/pkg-config"
export PKG_CONFIG_LIBDIR="${PREFIX}/lib/devkit/lib/pkgconfig"
export PKG_CONFIG_PATH="${PREFIX}/lib/devkit/lib/pkgconfig"
export PCRE2_SYS_STATIC=0
"${PKG_CONFIG}" --exists libpcre2-8
# Upstream metadata returns -L/-l flags, not an absolute shared-library filename.
# Check both flags; installed package tests verify the actual dynamic dependency.
read -r -a pcre2_libs <<<"$("${PKG_CONFIG}" --libs libpcre2-8)"
printf '%s\n' "${pcre2_libs[@]}" | grep -Fx -- "-L${PREFIX}/lib/devkit/lib"
printf '%s\n' "${pcre2_libs[@]}" | grep -Fx -- '-lpcre2-8'

test -x "${BUILD_PREFIX}/bin/rustup"
test -f "${BUILD_PREFIX}/lib/devkit/share/rust-toolchain/version"

RUST_TOOLCHAIN="$(cat "${BUILD_PREFIX}/lib/devkit/share/rust-toolchain/version")"
test "${RUST_TOOLCHAIN}" = 1.98.1

export RUSTUP_HOME="${SRC_DIR}/.rustup"
export CARGO_HOME="${SRC_DIR}/.cargo"
export CARGO_TARGET_DIR="${SRC_DIR}/target"
# Rattler-Build's temporary source directory is below this repository. Stop
# ripgrep's build script from discovering the devkit repository and embedding
# its commit hash in the upstream binary's version output.
export GIT_CEILING_DIRECTORIES="$(dirname "${SRC_DIR}")"

mkdir -p \
  "${RUSTUP_HOME}" \
  "${CARGO_HOME}" \
  "${CARGO_TARGET_DIR}" \
  "${PREFIX}/bin" \
  "${PREFIX}/lib/devkit/share/bash-completion/completions" \
  "${PREFIX}/lib/devkit/share/fish/vendor_completions.d" \
  "${PREFIX}/lib/devkit/share/man/man1" \
  "${PREFIX}/lib/devkit/share/zsh/site-functions"

devkit_rustup toolchain install "${RUST_TOOLCHAIN}" \
  --profile minimal \
  --no-self-update

# Cargo must not depend on rustup shims installed on the build host.
export RUSTC="$(devkit_rustup which --toolchain "${RUST_TOOLCHAIN}" rustc)"
export RUSTDOC="$(devkit_rustup which --toolchain "${RUST_TOOLCHAIN}" rustdoc)"

devkit_rustup run "${RUST_TOOLCHAIN}" cargo build \
  --locked \
  --profile release-lto \
  --features pcre2

binary="${CARGO_TARGET_DIR}/release-lto/rg"
test -x "${binary}"
install -m 0755 "${binary}" "${PREFIX}/bin/rg"

"${PREFIX}/bin/rg" --generate man >"${PREFIX}/lib/devkit/share/man/man1/rg.1"
"${PREFIX}/bin/rg" --generate complete-bash >"${PREFIX}/lib/devkit/share/bash-completion/completions/rg"
"${PREFIX}/bin/rg" --generate complete-fish >"${PREFIX}/lib/devkit/share/fish/vendor_completions.d/rg.fish"
"${PREFIX}/bin/rg" --generate complete-zsh >"${PREFIX}/lib/devkit/share/zsh/site-functions/_rg"
