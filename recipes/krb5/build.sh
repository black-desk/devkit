#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
# The release's configure scripts live under src and read GNU config
# from src/config, which is the copy to refresh.
cp "${BUILD_PREFIX}/lib/devkit/share/gnuconfig/"config.* src/config/
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"
export CPPFLAGS="${CPPFLAGS} -I${PREFIX}/lib/devkit/include/openssl-3.5.9 -I${PREFIX}/lib/devkit/include/keyutils-1.6.3"
export LDFLAGS="${LDFLAGS} -lgcc_s"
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
make DESTDIR="${DEVKIT_DESTDIR}" install KRB5_CONFIG_BINDIR="${PREFIX}/lib/devkit/libexec/krb5/bin" PKGCONFIG_DIR="${PREFIX}/lib/devkit/lib/pkgconfig"
cd ..
devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"

# These Kerberos ELF tools need the private libdir. sbin also contains the
# krb5-send-pr shell script and commands installed by dependencies.
for tool in gss-server kadmin.local kadmind kdb5_util kprop kpropd kproplog \
  krb5kdc sim_server sserver uuserver; do
  patchelf --set-rpath '$ORIGIN/../lib' "${DEVKIT_INSTALL_PREFIX}/lib/devkit/sbin/${tool}"
done
for plugin in "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib/krb5/plugins/"*/*.so; do
  patchelf --set-rpath '$ORIGIN/../../..' "${plugin}"
done
devkit_finish_install
