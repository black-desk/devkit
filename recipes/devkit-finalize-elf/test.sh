#!/usr/bin/env bash
set -ex

# The finalizer can rewrite channel libraries, so it loads only system libc.
dynamic="$("${PREFIX}/bin/llvm-readelf" -d "${PREFIX}/bin/devkit-finalize-elf")"
test "$(sed -n 's/.*(NEEDED).*\[\([^]]*\)\].*/\1/p' <<<"${dynamic}")" = libc.so.6
devkit-finalize-elf "$(mktemp -d)"
patchelf --version
