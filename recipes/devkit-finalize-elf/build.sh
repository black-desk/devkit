set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
# LDFLAGS adds channel library search paths. Let the compiler driver link
# this C helper using CFLAGS alone. The package test requires only libc.so.6.
"${CC}" ${CFLAGS} -std=c11 -o devkit-finalize-elf "${SRC_DIR}/finalize-elf.c"
install -D -m 0755 devkit-finalize-elf "${PREFIX}/bin/devkit-finalize-elf"
