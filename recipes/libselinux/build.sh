#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

export CPPFLAGS="${CPPFLAGS} $("${PKG_CONFIG}" --cflags libsepol)"
install_args=(
  "PREFIX=${PREFIX}"
  "LIBDIR=${PREFIX}/lib/devkit/lib"
  "SHLIBDIR=${PREFIX}/lib/devkit/lib"
  "INCLUDEDIR=${PREFIX}/lib/devkit/include/${PKG_NAME}-${PKG_VERSION}"
  "INCDIR=${PREFIX}/lib/devkit/include/${PKG_NAME}-${PKG_VERSION}/selinux"
  "SBINDIR=${PREFIX}/bin"
  "MANDIR=${PREFIX}/lib/devkit/share/man"
)
# The version map lists matchpathcon_filespec_add64 for the separate 32-bit
# large-file ABI. Use upstream's LLD option for that absent symbol on x86-64.
export EXTRA_LD_FLAGS=--undefined-version
make -j"${CPU_COUNT}" "${install_args[@]}"
# The full suite expects a sibling libsepol source tree for its static test
# links. Run the context and relabel tests available from this release alone.
make -C tests -j"${CPU_COUNT}" PCRE_LDLIBS="$("${PKG_CONFIG}" --libs libpcre2-8)" \
  test-context-level test-restorecon-digest test-restorecon-errors
# These test executables use the channel's PCRE2 and unwinder before ELF
# finalization.
LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" bash -c '
  cd tests
  ./test-context-level && ./test-restorecon-digest && ./test-restorecon-errors
'
# Python and Ruby bindings need SWIG and interpreter-specific build and
# installation dependencies. The channel does not yet supply SWIG or Ruby.
make "${install_args[@]}" DESTDIR="${DEVKIT_DESTDIR}" install
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
