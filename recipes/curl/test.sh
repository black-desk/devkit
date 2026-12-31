#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	test "$(command -v pkg-config)" = "${PREFIX}/bin/pkg-config"
	test ! -e "${PREFIX}/bin/curl-config"
	test ! -e "${PREFIX}/bin/wcurl"
	test ! -e "${PREFIX}/include/curl"
	test ! -e "${PREFIX}/lib/devkit/lib/cmake/CURL"
	test "$(readlink "${PREFIX}/lib/devkit/lib/libcurl.so")" = "libcurl.so.4.8.0"
	test "$(readlink "${PREFIX}/lib/devkit/lib/libcurl.so.4")" = "libcurl.so.4.8.0"
	unset LD_LIBRARY_PATH LD_PRELOAD
	curl_config="${PREFIX}/lib/devkit/libexec/curl/bin/curl-config"
	"${PREFIX}/bin/clang" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" -O2 -fPIC \
		$("${curl_config}" --cflags) tests/probe.c \
		$("${curl_config}" --libs) \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o library-probe
	"${PREFIX}/bin/clang" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" -O2 -fPIC \
		$("${curl_config}" --cflags) tests/probe.c \
		$("${curl_config}" --static-libs) \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o static-probe
	./library-probe
	./static-probe
	curl_version="$("${PREFIX}/bin/curl" --version)"
	printf '%s\n' "$curl_version" | grep -F "libcurl/${PKG_VERSION}"
	printf '%s\n' "$curl_version" | grep -F "OpenSSL/${OPENSSL_VERSION}"
	printf '%s\n' "$curl_version" | grep -F 'libz'
	printf 'devkit libcurl transfer\n' >curl-input.txt
	"${PREFIX}/bin/curl" --fail --silent --show-error \
		"file://${PWD}/curl-input.txt" >curl-output.txt
	cmp curl-input.txt curl-output.txt
	curl_config="${PREFIX}/lib/devkit/libexec/curl/bin/curl-config"
	test -x "${curl_config}"
	sh -n "${curl_config}"
	test "$("${curl_config}" --prefix)" = "${PREFIX}"
	test "$("${curl_config}" --built-shared)" = "yes"
	test "$("${curl_config}" --version)" = "libcurl ${PKG_VERSION}"
	curl_cflags="$("${curl_config}" --cflags)"
	test "${curl_cflags# }" = "-I${PREFIX}/lib/devkit/include/curl-${PKG_VERSION}"
	test "$("${curl_config}" --libs)" = "-L${PREFIX}/lib/devkit/lib -lcurl"
	test "$("${curl_config}" --ca)" = "${PREFIX}/lib/devkit/etc/ssl/certs/ca-certificates.crt"
	test "$("${curl_config}" --cc)" = "${PREFIX}/bin/clang"
	test "$("${curl_config}" --ssl-backends)" = "OpenSSL"
	"${curl_config}" --features | grep -Fx SSL
	"${curl_config}" --features | grep -Fx libz
	"${curl_config}" --protocols | grep -Fx HTTPS
	"${curl_config}" --protocols | grep -Fx FTP
	"${curl_config}" --features | grep -Fx HTTP2
	"${curl_config}" --protocols | grep -Fx SFTP
	"${curl_config}" --static-libs | grep -F "${PREFIX}/lib/devkit/lib/libcurl.a"
	if readelf -d static-probe | grep -F 'Shared library: [libcurl.so'; then exit 1; fi
	"${curl_config}" --checkfor ${PKG_VERSION}
	if "${curl_config}" --checkfor 8.23.0 >/dev/null 2>&1; then exit 1; fi
	"${curl_config}" --help | grep -F -- --static-libs
	if "${curl_config}" --not-an-option >/dev/null 2>&1; then exit 1; fi
	export PKG_CONFIG_LIBDIR="${PREFIX}/lib/devkit/lib/pkgconfig"
	unset PKG_CONFIG_PATH
	pc_path="$("${PREFIX}/bin/pkg-config" --path libcurl)"
	test "${pc_path}" = "${PREFIX}/lib/devkit/lib/pkgconfig/libcurl.pc"
	cflags="$("${PREFIX}/bin/pkg-config" --cflags libcurl)"
	cflags="${cflags% }"
	printf '%s\n' $cflags | grep -Fx -- "-I${PREFIX}/lib/devkit/include/curl-${PKG_VERSION}"
	libs="$("${PREFIX}/bin/pkg-config" --libs libcurl)"
	libs="${libs% }"
	test "$libs" = "-L${PREFIX}/lib/devkit/lib -lcurl"
	static_libs="$("${PREFIX}/bin/pkg-config" --static --libs libcurl)"
	static_libs="${static_libs% }"
	printf '%s\n' "$static_libs" | grep -F -- "-lcurl"
	printf '%s\n' "$static_libs" | grep -F -- "-lnghttp2"
	test "$("${PREFIX}/bin/pkg-config" --modversion libcurl)" = "${PKG_VERSION}"
	static_libs="${static_libs/-lcurl/${PREFIX}/lib/devkit/lib/libcurl.a}"
	"${PREFIX}/bin/clang" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" -O2 \
		$("${PREFIX}/bin/pkg-config" --cflags libcurl) tests/probe.c ${static_libs} \
		"-Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib" -o pc-static-probe
	./pc-static-probe
	if readelf -d pc-static-probe | grep -F 'Shared library: [libcurl.so'; then exit 1; fi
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
