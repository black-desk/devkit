#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	"${PREFIX}/bin/openssl" version | grep -F "OpenSSL ${PKG_VERSION}"
	test "$("${PREFIX}/bin/openssl" version -d)" = "OPENSSLDIR: \"${PREFIX}/lib/devkit/etc/ssl\""
	test "$("${PREFIX}/bin/openssl" version -m)" = \
		"MODULESDIR: \"${PREFIX}/lib/devkit/lib/ossl-modules\""
	test "$(readlink "${PREFIX}/lib/devkit/etc/ssl/cert.pem")" = "certs/ca-certificates.crt"
	test -f "${PREFIX}/lib/devkit/etc/ssl/certs/ca-certificates.crt"
	"${PREFIX}/bin/openssl" list -providers | grep -F default
	"${PREFIX}/bin/openssl" list -providers -provider legacy | grep -F legacy
	test ! -e "${PREFIX}/include/openssl"
	test ! -e "${PREFIX}/bin/c_rehash"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
