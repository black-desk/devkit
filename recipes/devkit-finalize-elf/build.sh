set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
"${CC}" ${CFLAGS} -std=c11 -o devkit-finalize-elf "${SRC_DIR}/finalize-elf.c"
install -D -m 0755 devkit-finalize-elf "${PREFIX}/bin/devkit-finalize-elf"
