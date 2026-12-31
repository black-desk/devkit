#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
smoke)
	export PKG_CONFIG_LIBDIR="${PREFIX}/lib/devkit/lib/pkgconfig"
	unset PKG_CONFIG_PATH
	test "$(command -v pkgconf)" = "${PREFIX}/bin/pkgconf"
	pc_path="$("${PREFIX}/bin/pkgconf" --path zlib)"
	test "$pc_path" = "${PKG_CONFIG_LIBDIR}/zlib.pc"
	cflags="$("${PREFIX}/bin/pkgconf" --cflags zlib)"
	cflags="${cflags% }"
	test "$cflags" = "-I${PREFIX}/lib/devkit/include/zlib-${PKG_VERSION}"
	libs="$("${PREFIX}/bin/pkgconf" --libs zlib)"
	libs="${libs% }"
	test "$libs" = "-L${PREFIX}/lib/devkit/lib -lz"
	test "$("${PREFIX}/bin/pkgconf" --modversion zlib)" = "${PKG_VERSION}"
	test ! -e "${PREFIX}/include/zlib.h"
	test ! -e "${PREFIX}/lib/libz.so"
	test ! -e "${PREFIX}/lib/libz.a"
	"${PREFIX}/bin/clang" --no-default-config \
		--config="${PREFIX}/lib/devkit/share/devkit/clang.cfg" \
		${cflags} -x c - ${libs} \
		"-Wl,-rpath,${PREFIX}/lib/devkit/lib" -o zlib-probe <<'C'
#include <zlib.h>

#include <stdio.h>

int main(void) {
  z_stream stream = {0};
  if (deflateInit(&stream, 1) != Z_OK) {
    return 1;
  }
  printf("%s\n", zlibVersion());
  deflateEnd(&stream);
  return 0;
}
C
	test "$(./zlib-probe)" = "${PKG_VERSION}"
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
