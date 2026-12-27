#!/usr/bin/env bash
set -euxo pipefail

# tzdata and tzcode ship overlapping metadata files, so rattler-build keeps
# tzcode in its own directory. The upstream Makefile expects one tree.
mv tzcode/* .

# The upstream Makefile builds zic and generates the text forms with awk. The
# compiler and make come from the channel; the host awk is a build-time tool
# for a data-only package, and the text forms are deterministic for the same
# input.
make -e \
  CC="${BUILD_PREFIX}/bin/clang" \
  DESTDIR=./build \
  EXPIRES_LINE=1 \
  USRDIR='' \
  TZDATA_TEXT='tzdata.zi leapseconds leap-seconds.list' \
  install

mkdir -p "${PREFIX}/share"
mv ./build/share/zoneinfo "${PREFIX}/share/"
