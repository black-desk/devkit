#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

# PAM modules must match the host's login stack and module lookup path.
# Ship the upstream CLI tools and the Go-based captree independently of PAM.
build_args=(
  "CC=${CC}"
  "LD=${CC} -Wl,-x -shared"
  "AR=${AR}" "RANLIB=${RANLIB}" "OBJCOPY=${OBJCOPY}"
  "BUILD_CFLAGS=${CFLAGS}"
  USE_GPERF=no
  "prefix=${PREFIX}" lib=lib/devkit/lib sbindir=bin
  "MANDIR=${PREFIX}/lib/devkit/share/man"
  "INCDIR=${PREFIX}/lib/devkit/include/${PKG_NAME}-${PKG_VERSION}"
)
# Use the release's capability name table generator on any build host.
native_args=("${build_args[@]}" PAM_CAP=no GOLANG=no)
make "${native_args[@]}" -j"${CPU_COUNT}"
make "${native_args[@]}" test
# captree is the installed Go tool. The other Go programs are examples or
# tests, and upstream distributes the Go libraries through the module proxy.
# Upstream's captree target does not pull in the PSX module target on its own.
GOPATH="${SRC_DIR}/.go-path" GOCACHE="${SRC_DIR}/.go-build-cache" \
  GOENV=off GOWORK=off GOTOOLCHAIN=local GOTELEMETRY=off \
  make -C go "${build_args[@]}" CGO_REQUIRED=0 \
  GO_BUILD_FLAGS='-trimpath -buildvcs=false' PSXGOPACKAGE captree
# Upstream skips the system ldconfig when installing to a staging root.
make "${native_args[@]}" DESTDIR="${DEVKIT_DESTDIR}" install
install -m 0755 go/captree "${DEVKIT_INSTALL_PREFIX}/bin/captree"
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
