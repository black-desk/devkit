#!/usr/bin/env bash
set -ex

test "$(cat "${PREFIX}/lib/devkit/share/rust-toolchain/version")" = "${PKG_VERSION}"
