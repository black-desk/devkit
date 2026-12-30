#!/usr/bin/env bash
set -ex

test -d "${PREFIX}/${SYSROOT_TRIPLET}/sysroot/lib64"
test -f "${PREFIX}/${SYSROOT_TRIPLET}/sysroot/usr/include/stdio.h"
test -f "${PREFIX}/${SYSROOT_TRIPLET}/sysroot/usr/include/gnu/stubs-64.h"
test -f "${PREFIX}/${SYSROOT_TRIPLET}/sysroot/usr/include/linux/version.h"
test -f "${PREFIX}/${SYSROOT_TRIPLET}/sysroot/lib64/ld-linux-x86-64.so.2"
test -f "${PREFIX}/${SYSROOT_TRIPLET}/sysroot/lib64/libc.so.6"
test -f "${PREFIX}/${SYSROOT_TRIPLET}/sysroot/usr/lib64/crt1.o"
test -f "${PREFIX}/${SYSROOT_TRIPLET}/sysroot/usr/lib64/libc.so"
test -f "${PREFIX}/${SYSROOT_TRIPLET}/sysroot/usr/lib64/libc_nonshared.a"
test -f "${PREFIX}/${SYSROOT_TRIPLET}/sysroot/usr/lib64/libmvec_nonshared.a"
test -z "$(find "${PREFIX}/${SYSROOT_TRIPLET}/sysroot" -xtype l -print)"
test "$(readlink "${PREFIX}/${SYSROOT_TRIPLET}/sysroot/lib64")" = usr/lib64
test ! -L "${PREFIX}/${SYSROOT_TRIPLET}/sysroot/usr/lib64"
