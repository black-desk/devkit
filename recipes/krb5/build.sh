#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export LDFLAGS="${LDFLAGS} -Wl,-rpath,${PREFIX}/lib/devkit/lib"
# The release's configure scripts live under src and read GNU config
# from src/config, which is the copy to refresh.
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/"config.* src/config/
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"
export CPPFLAGS="${CPPFLAGS} -I${PREFIX}/lib/devkit/include/openssl-3.5.9 -I${PREFIX}/lib/devkit/include/keyutils-1.6.3"
export LDFLAGS="${LDFLAGS} -lgcc_s -Wl,-rpath,${SRC_DIR}/src/lib"
cd src
# MIT's official release includes configure; unlike the Git snapshot used by
# forge, it does not require autoreconf. Keep forge's native feature baseline.
# Explicit NLS makes a missing msgfmt an error instead of silently dropping it.
./configure --prefix="${PREFIX}" \
  --datarootdir="${PREFIX}/lib/devkit/share" \
  --libexecdir="${PREFIX}/lib/devkit/libexec" \
  --sysconfdir="${PREFIX}/lib/devkit/etc" \
  --localstatedir="${PREFIX}/lib/devkit/var" \
  --sbindir="${PREFIX}/lib/devkit/sbin" --libdir="${PREFIX}/lib/devkit/lib" --includedir="${PREFIX}/lib/devkit/include/krb5-${LIBRARY_VERSION}" \
  --without-tcl --without-readline --with-libedit --with-crypto-impl=openssl \
  --with-keyutils=yes --without-system-verto --enable-nls
make -j"${CPU_COUNT}"
# MIT Makefiles use PKGCONFIG_DIR, unlike Automake's pkgconfigdir.
make install KRB5_CONFIG_BINDIR="${PREFIX}/lib/devkit/libexec/krb5/bin" PKGCONFIG_DIR="${PREFIX}/lib/devkit/lib/pkgconfig"
cd ..
devkit-finalize-elf "${PREFIX}"

# The private administration tools and plugins find Kerberos libraries from
# their own installation directories.
for tool in "${PREFIX}/lib/devkit/sbin/"*; do
  patchelf --set-rpath '$ORIGIN/../lib' "${tool}"
done
for plugin in "${PREFIX}/lib/devkit/lib/krb5/plugins/"*/*.so; do
  patchelf --set-rpath '$ORIGIN/../../..' "${plugin}"
done
