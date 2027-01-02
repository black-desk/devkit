#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"
# CMake finds libacl through the linker but uses its pkg-config entry only
# for the version. Supply the versioned include path for the ACL probes and
# for bsdtar, which includes acl/libacl.h when the library is detected.
acl_cflags="$("${PKG_CONFIG}" --cflags libacl)"
# Find programs on the build PATH without re-rooting it. Give the CMake find
# modules explicit header paths because the channel isolates them by version.
CFLAGS="${CFLAGS} ${acl_cflags}" \
devkit_cmake_configure_package -S . -B build \
  -DCMAKE_INSTALL_INCLUDEDIR="lib/devkit/include/libarchive-${LIBRARY_VERSION}" \
  -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER \
  -DENABLE_TEST=ON -DENABLE_LZO=ON -DENABLE_LZ4=ON -DENABLE_LZMA=ON \
  -DENABLE_ZSTD=ON -DENABLE_ZLIB=ON -DENABLE_BZip2=ON -DENABLE_OPENSSL=ON \
  -DENABLE_LIBXML2=ON -DENABLE_EXPAT=OFF -DENABLE_NETTLE=OFF -DENABLE_CNG=OFF \
  -DENABLE_ICONV=ON -DENABLE_ACL=ON \
  -DACL_LIBRARY="${PREFIX}/lib/devkit/lib/libacl.so" \
  -DICONV_INCLUDE_DIR="${PREFIX}/lib/devkit/include/libiconv-1.18" -DLIBICONV_PATH="${PREFIX}/lib/devkit/lib/libiconv.so" \
  -DZLIB_INCLUDE_DIR="${PREFIX}/lib/devkit/include/zlib-1.3.2" -DZLIB_LIBRARY="${PREFIX}/lib/devkit/lib/libz.so" \
  -DBZIP2_INCLUDE_DIR="${PREFIX}/lib/devkit/include/bzip2-1.0.8" -DBZIP2_LIBRARY_RELEASE="${PREFIX}/lib/devkit/lib/libbz2.so" \
  -DLIBLZMA_INCLUDE_DIR="${PREFIX}/lib/devkit/include/liblzma-5.8.3" -DLIBLZMA_LIBRARY="${PREFIX}/lib/devkit/lib/liblzma.so" \
  -DLZO2_INCLUDE_DIR="${PREFIX}/lib/devkit/include/lzo-2.10" -DLZO2_LIBRARY="${PREFIX}/lib/devkit/lib/liblzo2.so" \
  -DLZ4_INCLUDE_DIR="${PREFIX}/lib/devkit/include/lz4-1.10.0" -DLZ4_LIBRARY="${PREFIX}/lib/devkit/lib/liblz4.so" \
  -DZSTD_INCLUDE_DIR="${PREFIX}/lib/devkit/include/zstd-1.5.7" -DZSTD_LIBRARY="${PREFIX}/lib/devkit/lib/libzstd.so" \
  -DOPENSSL_INCLUDE_DIR="${PREFIX}/lib/devkit/include/openssl-3.5.9" \
  -DOPENSSL_CRYPTO_LIBRARY="${PREFIX}/lib/devkit/lib/libcrypto.so" -DOPENSSL_SSL_LIBRARY="${PREFIX}/lib/devkit/lib/libssl.so" \
  -DLIBXML2_INCLUDE_DIR="${PREFIX}/lib/devkit/include/libxml2-2.15.4/libxml2" -DLIBXML2_LIBRARY="${PREFIX}/lib/devkit/lib/libxml2.so"
# CMake requires iconv for the libxml2 backend, unlike the forge Autotools
# configuration. Use the existing channel libiconv to preserve XML support.
# Expat and Nettle remain disabled as in forge; retain the GPL/LZO backends.
for feature in HAVE_LIBLZO2 HAVE_LIBLZ4 HAVE_LIBLZMA HAVE_LIBZSTD HAVE_LIBZ HAVE_LIBBZ2 HAVE_LIBXML2 ARCHIVE_ACL_LIBACL; do
  grep -q "^#define ${feature} 1" build/config.h
done
cmake --build build --parallel "${CPU_COUNT}"
ctest --test-dir build --output-on-failure --parallel "${CPU_COUNT}"
devkit_cmake_install build
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
