set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
# Disable the unwinder to keep the finalizer free of channel runtime
# dependencies. Clear rattler-build's LD_RUN_PATH to avoid a build-time RPATH.
unset LD_RUN_PATH
install -d "${PREFIX}/bin"
"${CC}" ${CPPFLAGS} --unwindlib=none -Qunused-arguments -std=c11 -O2 -Wall -Wextra -Werror \
  -o "${PREFIX}/bin/devkit-finalize-elf" "${SRC_DIR}/finalize-elf.c"
