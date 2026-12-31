#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

: "${PCRE2_VERSION:?rattler-build must provide PCRE2_VERSION}"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"

# Match forge's complete interfaces and use upstream's relocatable CMake exports.
# libedit supplies pcre2test's readline interface without another readline library.
CFLAGS="${CFLAGS} -O3" \
devkit_cmake_configure_package -S . -B build \
  -DPCRE2_CONFIG_INSTALL_DIR=lib/devkit/libexec/pcre2/bin \
  -DCMAKE_INSTALL_INCLUDEDIR="lib/devkit/include/pcre2-${PCRE2_VERSION}" \
  -DCMAKE_FIND_ROOT_PATH="${PREFIX};${SYSROOT}" \
  -DCMAKE_DISABLE_FIND_PACKAGE_Readline=ON \
  -DBUILD_SHARED_LIBS=ON -DBUILD_STATIC_LIBS=ON \
  -DPCRE2_BUILD_PCRE2_8=ON -DPCRE2_BUILD_PCRE2_16=ON -DPCRE2_BUILD_PCRE2_32=ON \
  -DPCRE2_SUPPORT_JIT=ON -DPCRE2_SUPPORT_UNICODE=ON \
  -DPCRE2_BUILD_PCRE2GREP=ON -DPCRE2_BUILD_TESTS=ON \
  -DPCRE2_SUPPORT_LIBZ=ON -DPCRE2_SUPPORT_LIBBZ2=ON \
  -DPCRE2_SUPPORT_LIBEDIT=ON -DPCRE2_SUPPORT_LIBREADLINE=OFF \
  -DZLIB_INCLUDE_DIR="${PREFIX}/lib/devkit/include/zlib-1.3.2" \
  -DZLIB_LIBRARY="${PREFIX}/lib/devkit/lib/libz.so" \
  -DBZIP2_INCLUDE_DIR="${PREFIX}/lib/devkit/include/bzip2-1.0.8" \
  -DBZIP2_LIBRARY_RELEASE="${PREFIX}/lib/devkit/lib/libbz2.so" \
  -DEDITLINE_INCLUDE_DIR="${PREFIX}/lib/devkit/include/libedit-3.1.20260512/editline" \
  -DEDITLINE_LIBRARY="${PREFIX}/lib/devkit/lib/libedit.so"
cmake --build build --parallel "${CPU_COUNT}"
ctest --test-dir build --output-on-failure --parallel "${CPU_COUNT}"
cmake --install build

# Check that a C consumer can use the installed header and shared library
# before the build prefix is packaged. See the installed-test review note.
cat >"${SRC_DIR}/devkit-consumer.c" <<'EOF'
#define PCRE2_CODE_UNIT_WIDTH 8
#include <pcre2.h>

#include <stdio.h>

int main(void) {
  int error_code;
  PCRE2_SIZE error_offset;
  pcre2_code *code = pcre2_compile(
    (PCRE2_SPTR)"devkit", PCRE2_ZERO_TERMINATED, 0,
    &error_code, &error_offset, NULL
  );
  if (code == NULL) {
    return 1;
  }
  pcre2_code_free(code);
  puts("pcre2");
  return 0;
}
EOF

"${CC}" \
  ${CFLAGS} ${LDFLAGS} \
  -I"${PREFIX}/lib/devkit/include/pcre2-${PCRE2_VERSION}" \
  "${SRC_DIR}/devkit-consumer.c" \
  "${PREFIX}/lib/devkit/lib/libpcre2-8.so" \
  -o "${SRC_DIR}/devkit-consumer"

# Load the staged libpcre2-8.so.0 when running the build-time probe.
env -u LD_PRELOAD LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" "${SRC_DIR}/devkit-consumer"
devkit-finalize-elf "${PREFIX}"

# The three code-unit libraries use only glibc. The POSIX wrapper and tools
# use channel libraries and keep the paths installed by the finalizer.
for width in 8 16 32; do
  patchelf --remove-rpath "$(realpath "${PREFIX}/lib/devkit/lib/libpcre2-${width}.so.0")"
done
