#!/usr/bin/env bash
set -ex

BUILD_PREFIX="${PREFIX}/build-tools"
SYSROOT_TRIPLET=x86_64-example-linux-gnu
helper="${PREFIX}/lib/devkit/share/devkit/clang-env.sh"
mkdir -p "${BUILD_PREFIX}/bin" "${BUILD_PREFIX}/${SYSROOT_TRIPLET}/sysroot" "${BUILD_PREFIX}/x86_64-pc-linux-gnu/sysroot"
install -m 0755 /dev/null "${BUILD_PREFIX}/bin/clang"
install -m 0755 /dev/null "${BUILD_PREFIX}/bin/clang++"
if (source "${helper}"); then exit 1; fi
install -m 0755 /dev/null "${BUILD_PREFIX}/bin/ld.lld"
source "${helper}"
test "${SYSROOT}" = "${BUILD_PREFIX}/${SYSROOT_TRIPLET}/sysroot"
bash --noprofile --norc -eu -c '
	test "${CPPFLAGS}" = "--no-default-config --config=$1/lib/devkit/share/devkit/clang.cfg" &&
	test "${CFLAGS}" = "${CPPFLAGS} -O2 -fPIC" &&
	test "${CXXFLAGS}" = "${CFLAGS}" &&
	test "${ASMFLAGS}" = "${CFLAGS}" &&
	test "${LDFLAGS}" = "${CPPFLAGS} -L$2/lib/devkit/lib -Wl,-rpath-link,$2/lib/devkit/lib"
' bash "${BUILD_PREFIX}" "${PREFIX}"
bash --noprofile --norc -c '
	test "${CC}" = "$1/bin/clang" &&
	test "${CXX}" = "$1/bin/clang++" &&
	test "${LD}" = "$1/bin/ld.lld"
' bash "${BUILD_PREFIX}"
unset SYSROOT_TRIPLET
source "${helper}"
test "${SYSROOT_TRIPLET}" = x86_64-pc-linux-gnu
test "${SYSROOT}" = "${BUILD_PREFIX}/x86_64-pc-linux-gnu/sysroot"
