#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/cmake-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
devkit_cmake_configure_package -S . -B build \
  -DCMAKE_INSTALL_INCLUDEDIR="lib/devkit/include/libssh2-${LIBRARY_VERSION}" \
  -DBUILD_SHARED_LIBS=ON -DBUILD_STATIC_LIBS=OFF -DCRYPTO_BACKEND=OpenSSL \
  -DOPENSSL_INCLUDE_DIR="${PREFIX}/lib/devkit/include/openssl-3.5.9" \
  -DOPENSSL_CRYPTO_LIBRARY="${PREFIX}/lib/devkit/lib/libcrypto.so" \
  -DOPENSSL_SSL_LIBRARY="${PREFIX}/lib/devkit/lib/libssl.so" \
  -DENABLE_ZLIB_COMPRESSION=ON -DZLIB_INCLUDE_DIR="${PREFIX}/lib/devkit/include/zlib-1.3.2" \
  -DZLIB_LIBRARY="${PREFIX}/lib/devkit/lib/libz.so" -DBUILD_TESTING=ON \
  -DRUN_DOCKER_TESTS=OFF -DRUN_SSHD_TESTS=OFF
# SSH-service integration tests are deferred until OpenSSH is packaged.
# Keep standalone tests enabled without depending on host sshd or Docker.
cmake --build build --parallel "${CPU_COUNT}"
ctest --test-dir build --output-on-failure
devkit_cmake_install build
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
