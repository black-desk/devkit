#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
metadata)
	export PKG_CONFIG_LIBDIR="${PREFIX}/lib/devkit/lib/pkgconfig"
	unset PKG_CONFIG_PATH
	test "$(command -v pkg-config)" = "${PREFIX}/bin/pkg-config"
	pc_path="$("${PREFIX}/bin/pkg-config" --path libpcre2-8)"
	cflags="$("${PREFIX}/bin/pkg-config" --cflags libpcre2-8)"
	cflags="${cflags% }"
	test "$cflags" = "-I${PREFIX}/lib/devkit/include/pcre2-${PKG_VERSION}"
	libs="$("${PREFIX}/bin/pkg-config" --libs libpcre2-8)"
	libs="${libs% }"
	test "$libs" = "-L${PREFIX}/lib/devkit/lib -lpcre2-8"
	test "$("${PREFIX}/bin/pkg-config" --modversion libpcre2-8)" = "${PKG_VERSION}"
	posix_libs="$("${PREFIX}/bin/pkg-config" --libs libpcre2-posix)"
	posix_libs="${posix_libs% }"
	test "$posix_libs" = "-L${PREFIX}/lib/devkit/lib -lpcre2-posix"
	test ! -e "${PREFIX}/include/pcre2.h"
	test ! -e "${PREFIX}/bin/pcre2-config"
	pcre2_config="${PREFIX}/lib/devkit/libexec/pcre2/bin/pcre2-config"
	test "$("${pcre2_config}" --prefix)" = "${PREFIX}"
	test "$("${pcre2_config}" --exec-prefix)" = "${PREFIX}"
	test "$("${pcre2_config}" --version)" = "${PKG_VERSION}"
	test "$("${pcre2_config}" --cflags)" = "-I${PREFIX}/lib/devkit/include/pcre2-${PKG_VERSION}"
	test "$("${pcre2_config}" --libs8)" = "-L${PREFIX}/lib/devkit/lib -lpcre2-8"
	test "$("${pcre2_config}" --cflags-posix)" = "-I${PREFIX}/lib/devkit/include/pcre2-${PKG_VERSION} -DPCRE2POSIX_SHARED"
	test "$("${pcre2_config}" --libs-posix)" = "-L${PREFIX}/lib/devkit/lib -lpcre2-posix -lpcre2-8"
	test "$("${pcre2_config}" --prefix=/opt/pcre2-override --prefix)" = "/opt/pcre2-override"
	test "$("${pcre2_config}" --exec-prefix=/opt/pcre2-override \
		--exec-prefix)" = "/opt/pcre2-override"
	test "$("${pcre2_config}" --version --libs8)" = \
		"$(printf '%s\n%s' "${PKG_VERSION}" "-L${PREFIX}/lib/devkit/lib -lpcre2-8")"
	test "$("${pcre2_config}" --libs16)" = "-L${PREFIX}/lib/devkit/lib -lpcre2-16"
	test "$("${pcre2_config}" --libs32)" = "-L${PREFIX}/lib/devkit/lib -lpcre2-32"
	if "${pcre2_config}" --not-an-option >/dev/null; then exit 1; fi
	;;
features)
	bash tests/features.sh
	;;
development)
	bash tests/development.sh
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
