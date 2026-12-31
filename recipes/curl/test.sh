#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	test ! -e "${PREFIX}/bin/curl-config"
	test ! -e "${PREFIX}/bin/wcurl"
	test ! -e "${PREFIX}/include/curl"
	test ! -e "${PREFIX}/lib/devkit/lib/cmake/CURL"
	test "$(readlink "${PREFIX}/lib/devkit/lib/libcurl.so")" = "libcurl.so.4.8.0"
	test "$(readlink "${PREFIX}/lib/devkit/lib/libcurl.so.4")" = "libcurl.so.4.8.0"
	unset LD_LIBRARY_PATH LD_PRELOAD
	curl_version="$("${PREFIX}/bin/curl" --version)"
	printf '%s\n' "$curl_version" | grep -F "libcurl/${PKG_VERSION}"
	printf '%s\n' "$curl_version" | grep -F "OpenSSL/${OPENSSL_VERSION}"
	printf '%s\n' "$curl_version" | grep -F 'libz'
	printf 'devkit libcurl transfer\n' >curl-input.txt
	"${PREFIX}/bin/curl" --fail --silent --show-error \
		"file://${PWD}/curl-input.txt" >curl-output.txt
	cmp curl-input.txt curl-output.txt
	curl_dependencies="$(ldd "${PREFIX}/bin/curl")"
	echo "$curl_dependencies" | grep -F 'libcurl.so.4 =>' | grep -F "${PREFIX}/"
	echo "$curl_dependencies" | grep -F 'libssl.so.3 =>' | grep -F "${PREFIX}/"
	echo "$curl_dependencies" | grep -F 'libcrypto.so.3 =>' | grep -F "${PREFIX}/"
	echo "$curl_dependencies" | grep -F 'libz.so.1 =>' | grep -F "${PREFIX}/"
	test -f "${PREFIX}/lib/devkit/etc/ssl/certs/ca-certificates.crt"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
