#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
export LDFLAGS="${LDFLAGS} -Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib"
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

# Meson is an orchestration tool supplied by the pinned Pixi environment.
# Use the declared channel libraries and disable Meson downloads and
# optional host integrations such as SELinux, libmount and profilers.
# The recipe tests the installed libraries and tools with a consumer probe.
meson setup build --prefix="${PREFIX}" --libdir=lib/devkit/lib \
  --includedir="lib/devkit/include/glib-${PKG_VERSION}" \
  --datadir=lib/devkit/share --libexecdir=lib/devkit/libexec \
  --sysconfdir=lib/devkit/etc --localstatedir=lib/devkit/var \
  --buildtype=release --default-library=shared --wrap-mode=nodownload \
  -Dgdb_autoload_dir="${PREFIX}/lib/devkit/lib" \
  -Dtests=false -Dinstalled_tests=false -Dintrospection=disabled \
  -Ddocumentation=false -Dman-pages=disabled -Dnls=disabled \
  -Dselinux=disabled -Dlibmount=disabled -Ddtrace=disabled \
  -Dsystemtap=disabled -Dsysprof=disabled
meson compile -C build -j "${CPU_COUNT}"
meson install -C build

# Post-link exception: Meson installs several executables and module directories.
# Normalize newly installed ELF to relative channel RUNPATH.
# TODO: upstream separate build/install RUNPATH support.
devkit-finalize-elf "${PREFIX}"

# rattler-build compiles unpackaged .py files on a temporary copy with the
# current time and a random path in the bytecode. Compile the tree here with
# checked hash invalidation so packaging finds every .pyc and adds none.
"${PREFIX}/bin/devkit-normalize-python-install" \
  --python "${PREFIX}/bin/python" "${PREFIX}"
