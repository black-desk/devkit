set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
# Disable the unwinder so the finalizer itself only needs the system libc.
install -d "${PREFIX}/bin"
"${CC}" ${CPPFLAGS} --unwindlib=none -Qunused-arguments -std=c11 -O2 -Wall -Wextra -Werror \
  -o "${PREFIX}/bin/devkit-finalize-elf" "${SRC_DIR}/finalize-elf.c"
