#!/usr/bin/env bash
set -euxo pipefail

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export SYSROOT="${BUILD_PREFIX}/${SYSROOT_TRIPLET:-x86_64-pc-linux-gnu}/sysroot"
export CC="${BUILD_PREFIX}/bin/clang"
export CXX="${BUILD_PREFIX}/bin/clang++"
DEVKIT_FLAGS="--no-default-config --config=${BUILD_PREFIX}/lib/devkit/share/devkit/clang.cfg"
export AR="${BUILD_PREFIX}/bin/llvm-ar"
export RANLIB="${BUILD_PREFIX}/bin/llvm-ranlib"
export NM="${BUILD_PREFIX}/bin/llvm-nm"
export STRIP="${BUILD_PREFIX}/bin/llvm-strip"
export OBJCOPY="${BUILD_PREFIX}/bin/llvm-objcopy"
export OBJDUMP="${BUILD_PREFIX}/bin/llvm-objdump"
export READELF="${BUILD_PREFIX}/bin/llvm-readelf"
export LD="${BUILD_PREFIX}/bin/ld.lld"
export PATH="${BUILD_PREFIX}/bin:${PATH}"
export CFLAGS="${DEVKIT_FLAGS} -O2 -fPIC"
export CXXFLAGS="${CFLAGS}"
export CPPFLAGS="${DEVKIT_FLAGS}"
export LDFLAGS="${DEVKIT_FLAGS} --ld-path=${BUILD_PREFIX}/bin/ld.lld -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib -Wl,-rpath,${PREFIX}/lib/devkit/lib"
test -d "${SYSROOT}"
test -x "${CC}"

export CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER="${CC}"
export RUSTFLAGS="-C link-arg=--no-default-config -C link-arg=--config=${BUILD_PREFIX}/lib/devkit/share/devkit/clang.cfg -C link-arg=-L${PREFIX}/lib/devkit/lib -C link-arg=-Wl,-rpath-link,${PREFIX}/lib/devkit/lib -C link-arg=-Wl,--enable-new-dtags,-rpath,\$ORIGIN/../lib/devkit/lib"
# Only upstream rustup/toolchain subprocesses receive this preload.
# Installed channel applications use their linked RUNPATH instead.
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
# Keep release optimization while reducing the memory needed by upstream's fat LTO.
export CARGO_PROFILE_RELEASE_LTO=thin
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-2}"

mkdir -p \
  "${RUSTUP_HOME}" \
  "${CARGO_HOME}" \
  "${CARGO_TARGET_DIR}" \
  "${PREFIX}/bin" \
  "${PREFIX}/lib/devkit/share/bash-completion/completions" \
  "${PREFIX}/lib/devkit/share/fish/vendor_completions.d" \
  "${PREFIX}/lib/devkit/share/zsh/site-functions"

export YAZI_NO_GITCL=1
export YAZI_GEN_COMPLETIONS=1
export VERGEN_BUILD_DATE=2026-09-01

devkit_rustup toolchain install "${RUST_TOOLCHAIN}" \
  --profile minimal \
  --no-self-update

# Cargo must not depend on rustup shims installed on the build host.
export RUSTC="$(devkit_rustup which --toolchain "${RUST_TOOLCHAIN}" rustc)"
export RUSTDOC="$(devkit_rustup which --toolchain "${RUST_TOOLCHAIN}" rustdoc)"

# tikv-jemalloc-sys runs jemalloc's configure on the build host, which takes
# the virtual-address width from cpuid (leaf 0x80000008) and the hugepage size
# from /proc/meminfo. A runner whose cpuid reports 57 bits built a different
# binary, so both values are pinned. The page size is not a host property here:
# yazi's .cargo/config.toml fixes it at 16 so that the allocator also works on
# 16 KiB and 64 KiB page kernels, and that choice is left alone.
#
# LG_VADDR is 48 and not 57 because it is the number of address bits
# jemalloc's radix tree keeps when it stores metadata in the high bits of a
# pointer, and 48 covers every address Linux gives a program on x86_64 unless
# the program asks for more: the kernel keeps ordinary mappings below 47 bits
# even with 5-level paging and only returns higher addresses to mmap calls
# with a hint above that (Documentation/arch/x86/x86_64/5level-paging.rst),
# which nothing in yazi does. It is also the value a build host without
# 5-level paging detects, so the binary is the one such hosts always built.
# LG_HUGEPAGE 21 is the 2 MiB hugepage that x86_64 Linux hosts report; Debian
# pins the same value and leaves LG_VADDR to its 48-bit build hosts.
export JEMALLOC_SYS_WITH_LG_VADDR=48
export JEMALLOC_SYS_WITH_LG_HUGEPAGE=21

# TODO: Lua and jemalloc are vendored copies that this recipe builds in-tree,
# so their build inputs are pinned here for this one consumer only. Build each
# as its own package and make yazi link against it, so the pins live with the
# library. Both crates can already link a system library: mlua through
# LUA_INC, LUA_LIB and LUA_LIB_NAME when the lua-src feature is off, and
# tikv-jemalloc-sys through JEMALLOC_OVERRIDE, which returns before
# configure and only emits the link flags. That jemalloc then has to export
# the _rjem_-prefixed symbols the bindings call, and yazi's narenas:1 has to
# be set elsewhere because JEMALLOC_SYS_WITH_MALLOC_CONF is ignored with an
# override. The maintenance plan has the details.

# mlua-sys builds Lua from the vendored lua-src crate, which enumerates the C
# sources with read_dir. The order follows the build host's directory order,
# and through the member order of liblua5.5.a it changes the layout of the
# binary. Override the crate with a patched copy of the same version. Cargo
# records the override by dropping the package's crates.io source and
# checksum from Cargo.lock; --locked cannot make that change itself, so the
# same edit is applied as a patch first.
tar -xzf "${SRC_DIR}/lua-src-551.0.1.crate" -C "${SRC_DIR}"
patch -d "${SRC_DIR}/lua-src-551.0.1" -p1 <"${RECIPE_DIR}/patches/lua-src-sort-sources.patch"
patch -d "${SRC_DIR}" -p1 <"${RECIPE_DIR}/patches/cargo-lock-lua-src.patch"
devkit_rustup run "${RUST_TOOLCHAIN}" cargo build \
  --locked --release --package yazi-fm --package yazi-cli \
  --config "patch.crates-io.lua-src.path='${SRC_DIR}/lua-src-551.0.1'"

for binary in yazi ya; do
  install -m 0755 "${CARGO_TARGET_DIR}/release/${binary}" "${PREFIX}/bin/${binary}"
  completion_dir=yazi-boot/completions
  [[ "$binary" == ya ]] && completion_dir=yazi-cli/completions
  install -m 0644 "${completion_dir}/${binary}.bash" "${PREFIX}/lib/devkit/share/bash-completion/completions/${binary}"
  install -m 0644 "${completion_dir}/${binary}.fish" "${PREFIX}/lib/devkit/share/fish/vendor_completions.d/${binary}.fish"
  install -m 0644 "${completion_dir}/_${binary}" "${PREFIX}/lib/devkit/share/zsh/site-functions/_${binary}"
done
