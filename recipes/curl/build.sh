#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
# Record compiler paths in the prefix relocated by Conda at installation.
test "${BUILD_PREFIX}" = "${PREFIX}"
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/"config.* .
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"
export CPPFLAGS="${CPPFLAGS} -I${PREFIX}/lib/devkit/include/krb5-1.22.2"
# Match the exact seed's native features. HTTP/3, IDN2, Brotli and LDAP
# are absent from its closure; do not discover host backends.
# curl overrides PKG_CONFIG_LIBDIR with <gssapi-root>/lib/pkgconfig during
# GSS-API detection. Point that root at the private library installation;
# the versioned header directory is supplied separately below.
./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" \
  --includedir="${PREFIX}/lib/devkit/include/curl-${CURL_VERSION}" \
  --enable-shared --enable-static --enable-websockets --enable-manual \
  --with-openssl --with-zlib --with-zstd --with-libpsl \
  --with-libssh2 --with-nghttp2 --with-gssapi="${PREFIX}/lib/devkit" \
  --with-gssapi-includes="${PREFIX}/lib/devkit/include/krb5-1.22.2" \
  --with-ca-bundle="${PREFIX}/lib/devkit/etc/ssl/certs/ca-certificates.crt" \
  --without-ca-path --without-ca-fallback \
  --without-ngtcp2 --without-quiche --without-libidn2 --without-libssh \
  --without-brotli --disable-ares --disable-ldap --disable-ldaps
# cd2nroff writes SOURCE_DATE_EPOCH into the installed manual pages.
export SOURCE_DATE_EPOCH=1788307200 # 2026-09-02 UTC, upstream release archive
make -j"${CPU_COUNT}"
make DESTDIR="${DEVKIT_DESTDIR}" install configbindir="${PREFIX}/lib/devkit/libexec/curl/bin" pkgconfigdir="${PREFIX}/lib/devkit/lib/pkgconfig"
rm -rf "${DEVKIT_INSTALL_PREFIX}/lib/cmake/CURL"
rm -f "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/libcurl.la" "${DEVKIT_INSTALL_PREFIX}/bin/wcurl"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
