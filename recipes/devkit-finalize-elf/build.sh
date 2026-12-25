set -euxo pipefail

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export SYSROOT="${BUILD_PREFIX}/${SYSROOT_TRIPLET:-x86_64-pc-linux-gnu}/sysroot"
if [[ "${SYSROOT_TRIPLET:-}" == x86_64-conda-linux-gnu ]]; then
  CC="${BUILD_PREFIX}/bin/clang-23"
  DEVKIT_FLAGS="--start-no-unused-arguments --no-default-config --sysroot=${SYSROOT} --gcc-install-dir=${BUILD_PREFIX}/lib/gcc/x86_64-conda-linux-gnu/16.2.0 --rtlib=compiler-rt --unwindlib=none --end-no-unused-arguments"
else
  CC="${BUILD_PREFIX}/bin/clang"
  # clang.cfg selects libunwind for C++; this program needs no unwinder, and
  # linking none keeps it free of every channel library, so it has no RUNPATH
  # to finalize with itself.
  DEVKIT_FLAGS="--no-default-config --config=${BUILD_PREFIX}/lib/devkit/share/devkit/clang.cfg --unwindlib=none"
fi
test -d "${SYSROOT}"
test -x "${CC}"

# The binary links nothing from the channel, so no rpath is recorded and the
# audit's $ORIGIN rule needs no exception for it. rattler-build exports
# LD_RUN_PATH=<prefix>/lib for the linker, which would become a DT_RPATH to a
# build-time path; drop it.
unset LD_RUN_PATH
install -d "${PREFIX}/bin"
"${CC}" ${DEVKIT_FLAGS} -Qunused-arguments -std=c11 -O2 -Wall -Wextra -Werror \
  -o "${PREFIX}/bin/devkit-finalize-elf" "${SRC_DIR}/finalize-elf.c"
