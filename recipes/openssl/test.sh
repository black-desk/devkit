#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	test "$(command -v pkg-config)" = "${PREFIX}/bin/pkg-config"
	"${PREFIX}/bin/openssl" version | grep -F "OpenSSL ${PKG_VERSION}"
	test "$("${PREFIX}/bin/openssl" version -d)" = "OPENSSLDIR: \"${PREFIX}/lib/devkit/etc/ssl\""
	test "$("${PREFIX}/bin/openssl" version -m)" = \
		"MODULESDIR: \"${PREFIX}/lib/devkit/lib/ossl-modules\""
	test "$(readlink "${PREFIX}/lib/devkit/etc/ssl/cert.pem")" = "certs/ca-certificates.crt"
	test -f "${PREFIX}/lib/devkit/etc/ssl/certs/ca-certificates.crt"
	"${PREFIX}/bin/openssl" list -providers | grep -F default
	"${PREFIX}/bin/openssl" list -providers -provider legacy | grep -F legacy
	export PKG_CONFIG_LIBDIR="${PREFIX}/lib/devkit/lib/pkgconfig"
	unset PKG_CONFIG_PATH
	pc_path="$("${PREFIX}/bin/pkg-config" --path libssl)"
	test "$pc_path" = "${PKG_CONFIG_LIBDIR}/libssl.pc"
	cflags="$("${PREFIX}/bin/pkg-config" --cflags libssl)"
	cflags="${cflags% }"
	test "$cflags" = "-I${PREFIX}/lib/devkit/include/openssl-${PKG_VERSION}"
	libs="$("${PREFIX}/bin/pkg-config" --libs libssl)"
	libs="${libs% }"
	test "$libs" = "-L${PREFIX}/lib/devkit/lib -lssl"
	test "$("${PREFIX}/bin/pkg-config" --modversion libssl)" = "${PKG_VERSION}"
	crypto_libs="$("${PREFIX}/bin/pkg-config" --libs libcrypto)"
	crypto_libs="${crypto_libs% }"
	test "$crypto_libs" = "-L${PREFIX}/lib/devkit/lib -lcrypto"
	"${PREFIX}/bin/clang" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" \
		${cflags} -x c - ${libs} ${crypto_libs} \
		"-Wl,-rpath,${PREFIX}/lib/devkit/lib" -o openssl-probe <<'C'
#include <openssl/crypto.h>
#include <openssl/ssl.h>
#include <openssl/opensslv.h>

#include <stdio.h>

int main(void) {
  if (OPENSSL_VERSION_NUMBER != OpenSSL_version_num()) {
    return 1;
  }
  SSL_CTX *context = SSL_CTX_new(TLS_client_method());
  if (context == NULL) {
    return 1;
  }
  SSL_CTX_free(context);
  puts(OPENSSL_VERSION_TEXT);
  return 0;
}
C
	./openssl-probe
	test ! -e "${PREFIX}/include/openssl"
	test ! -e "${PREFIX}/bin/c_rehash"
	grep -F 'set(OPENSSL_INCLUDE_DIR "${_ossl_prefix}/lib/devkit/include/openssl-'"${PKG_VERSION}"'")' "${PREFIX}/lib/devkit/lib/cmake/OpenSSL/OpenSSLConfig.cmake"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
