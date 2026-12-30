# Select the build tool and restrict metadata lookup to recipe host dependencies.
export PKG_CONFIG="${BUILD_PREFIX:?}/bin/pkg-config"
export PKG_CONFIG_LIBDIR="${PREFIX:?}/lib/devkit/lib/pkgconfig"
unset PKG_CONFIG_PATH
test -x "${PKG_CONFIG}"
