#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
# The static and shared libraries embed PKGBUILD. Use the source archive date.
args=(CC="${CC}" CXX="${CXX}" AR="${AR}"
  PKG_BUILD_DATE=2020-07-07
  CFLAGS="${CFLAGS}" CXXFLAGS="${CXXFLAGS}" CPPFLAGS="${CPPFLAGS} -I."
  LDFLAGS="${LDFLAGS}"
  PREFIX="${PREFIX}" LIBDIR="${PREFIX}/lib/devkit/lib" USRLIBDIR="${PREFIX}/lib/devkit/lib"
  INCLUDEDIR="${PREFIX}/lib/devkit/include/keyutils-${LIBRARY_VERSION}"
  BINDIR="${PREFIX}/bin" SBINDIR="${PREFIX}/lib/devkit/sbin"
  ETCDIR="${PREFIX}/lib/devkit/etc" SHAREDIR="${PREFIX}/lib/devkit/share/keyutils" MANDIR="${PREFIX}/lib/devkit/share/man")
make -j"${CPU_COUNT}" "${args[@]}"
# As in the seed recipe, do not run the kernel/root-dependent integration suite
# in package builders. Validate the library's userspace ABI without keyring writes.
make "${args[@]}" install

devkit-finalize-elf "${PREFIX}"
# libkeyutils itself uses only glibc. Private sbin tools look in sibling lib.
patchelf --remove-rpath "$(realpath "${PREFIX}/lib/devkit/lib/libkeyutils.so.1")"
for tool in key.dns_resolver request-key; do
  patchelf --set-rpath '$ORIGIN/../lib' "${PREFIX}/lib/devkit/sbin/${tool}"
done
