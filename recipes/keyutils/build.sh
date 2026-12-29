#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export PATH="${BUILD_PREFIX}/bin:${PATH}"
# Make expands $$ once; shell quotes preserve the literal loader token.
NATIVE_LDFLAGS="${LDFLAGS} -Wl,--enable-new-dtags,-rpath,'\$\$ORIGIN:\$\$ORIGIN/../lib/devkit/lib'"
# The static and shared libraries embed PKGBUILD. Use the source archive date.
args=(CC="${CC}" CXX="${CXX}" AR="${AR}"
  PKG_BUILD_DATE=2020-07-07
  CFLAGS="${CFLAGS}" CXXFLAGS="${CXXFLAGS}" CPPFLAGS="${CPPFLAGS} -I."
  LDFLAGS="${NATIVE_LDFLAGS}"
  PREFIX="${PREFIX}" LIBDIR="${PREFIX}/lib/devkit/lib" USRLIBDIR="${PREFIX}/lib/devkit/lib"
  INCLUDEDIR="${PREFIX}/lib/devkit/include/keyutils-${LIBRARY_VERSION}"
  BINDIR="${PREFIX}/bin" SBINDIR="${PREFIX}/lib/devkit/sbin"
  ETCDIR="${PREFIX}/lib/devkit/etc" SHAREDIR="${PREFIX}/lib/devkit/share/keyutils" MANDIR="${PREFIX}/lib/devkit/share/man")
make -j"${CPU_COUNT}" "${args[@]}"
# As in the seed recipe, do not run the kernel/root-dependent integration suite
# in package builders. Validate the library's userspace ABI without keyring writes.
make "${args[@]}" install

# The sbin tools live one level below bin. The Makefile's RUNPATH is relative
# to bin and resolves to a nonexistent lib/devkit/lib/devkit/lib from sbin, so
# key.dns_resolver and request-key could not find libkeyutils.
for tool in "${PREFIX}/lib/devkit/sbin/"*; do
  [[ -f "${tool}" ]] || continue
  patchelf --set-rpath '$ORIGIN:$ORIGIN/../lib' "${tool}"
done
