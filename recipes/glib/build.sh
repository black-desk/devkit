#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export PATH="${BUILD_PREFIX}/bin:${PATH}"
export CFLAGS="${DEVKIT_CLANG_FLAGS} -O2 -fPIC"
export CXXFLAGS="${CFLAGS}"
export CPPFLAGS=""
export LDFLAGS="${DEVKIT_CLANG_FLAGS} -L${PREFIX}/lib/devkit/lib -Wl,-rpath-link,${PREFIX}/lib/devkit/lib -Wl,--enable-new-dtags,-rpath,${PREFIX}/lib/devkit/lib"
export PKG_CONFIG="${BUILD_PREFIX}/bin/pkg-config"
export PKG_CONFIG_LIBDIR="${PREFIX}/lib/devkit/lib/pkgconfig"
export PKG_CONFIG_PATH="${PKG_CONFIG_LIBDIR}"

# Python helper shebangs must select the host/runtime interpreter.
export PATH="${PREFIX}/bin:${BUILD_PREFIX}/bin:${PATH}"
# Meson is an orchestration tool supplied by the pinned Pixi environment.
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
