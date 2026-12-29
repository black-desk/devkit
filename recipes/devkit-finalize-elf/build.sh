set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
# clang.cfg selects libunwind for C++; this program needs no unwinder, and
# linking none keeps it free of every channel library, so it has no RUNPATH
# to finalize with itself.
DEVKIT_FLAGS="${DEVKIT_CLANG_FLAGS} --unwindlib=none"

# The binary links nothing from the channel, so no rpath is recorded and the
# audit's $ORIGIN rule needs no exception for it. rattler-build exports
# LD_RUN_PATH=<prefix>/lib for the linker, which would become a DT_RPATH to a
# build-time path; drop it.
unset LD_RUN_PATH
install -d "${PREFIX}/bin"
"${CC}" ${DEVKIT_FLAGS} -Qunused-arguments -std=c11 -O2 -Wall -Wextra -Werror \
  -o "${PREFIX}/bin/devkit-finalize-elf" "${SRC_DIR}/finalize-elf.c"
