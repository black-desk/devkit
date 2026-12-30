#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export LDFLAGS="${LDFLAGS} -Wl,-rpath,${PREFIX}/lib/devkit/lib"
# TODO: Remove the recipe-local LLD workaround when the version maps match
# every component/configuration. Keep split tinfo and versioned symbols enabled.
# https://github.com/NixOS/nixpkgs/pull/309887
# https://github.com/NixOS/nixpkgs/issues/310727
# https://lists.gnu.org/archive/html/bug-ncurses/2024-05/msg00086.html
export LDFLAGS="${LDFLAGS} -lgcc_s -Wl,--undefined-version"
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/config.guess" config.guess
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/config.sub" config.sub
# ncurses probes ar flags and prefers -curvU; U keeps the real member
# timestamps, so the static archives differ from build to build. A preset
# ARFLAGS that names one of the probed choices is kept as is, and llvm-ar
# writes zero timestamps without U.
export ARFLAGS=-curv

# Ship both libncurses and the wide-character libncursesw ABI. Reset the build
# tree between configurations and install each variant's headers separately.
for mode in narrow wide; do
  wide_option=--disable-widec
  [[ "$mode" == narrow ]] || wide_option=--enable-widec
  header_subdir=ncurses
  [[ "$mode" == narrow ]] || header_subdir=ncursesw
  ./configure --prefix="${PREFIX}" \
    --datarootdir="${PREFIX}/lib/devkit/share" \
    --libexecdir="${PREFIX}/lib/devkit/libexec" \
    --sysconfdir="${PREFIX}/lib/devkit/etc" \
    --localstatedir="${PREFIX}/lib/devkit/var" \
    --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" --includedir="${PREFIX}/lib/devkit/include/ncurses-6.6/${header_subdir}" \
    --without-debug --without-ada --with-shared --disable-pkg-ldflags \
    --with-pkg-config --with-pkg-config-libdir="${PREFIX}/lib/devkit/lib/pkgconfig" \
    --disable-overwrite --enable-symlinks --enable-termcap --enable-pc-files \
    --with-termlib --with-versioned-syms --enable-mixed-case \
    --enable-relative-terminfo "${wide_option}"
  make -j"${CPU_COUNT}"
  make install CONFIG_BINDIR="${PREFIX}/lib/devkit/libexec/ncurses/bin"
  make distclean
done
# Post-link exception: narrow/wide builds install utilities and libraries with
# shared link flags; retain per-file paths until native install relinking is set.
# TODO: configure upstream target-specific install RUNPATH.
devkit-finalize-elf "${PREFIX}"
