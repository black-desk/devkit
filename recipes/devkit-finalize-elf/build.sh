set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
install -d "${PREFIX}/bin"
"${CC}" ${CFLAGS} -std=c11 \
  -o "${PREFIX}/bin/devkit-finalize-elf" "${SRC_DIR}/finalize-elf.c"
