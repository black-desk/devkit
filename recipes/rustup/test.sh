#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	unset LD_LIBRARY_PATH LD_PRELOAD
	export RUSTUP_HOME="${PWD}/.rustup"
	export CARGO_HOME="${PWD}/.cargo"
	export RUSTUP_TOOLCHAIN=""
	test "$(readlink "${PREFIX}/bin/rustup")" = "../lib/rustup/${PKG_VERSION}/rustup-init"
	readelf -d "${PREFIX}/lib/rustup/${PKG_VERSION}/rustup-init" | grep -F '(RUNPATH)'
	ldd "${PREFIX}/lib/rustup/${PKG_VERSION}/rustup-init" | grep -F 'libgcc_s.so.1 =>' | grep -F "${PREFIX}/"
	rustup --version >rustup-version.txt
	grep -Fx "rustup ${PKG_VERSION} (d95a37b6a 2026-08-13)" rustup-version.txt
	test "$(rustup toolchain list)" = "no installed toolchains"
	rustup show >rustup-show.txt
	grep -Fx "no active toolchain" rustup-show.txt
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
