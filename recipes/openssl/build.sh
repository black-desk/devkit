#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${OPENSSL_VERSION:?rattler-build must provide OPENSSL_VERSION}"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
export LDFLAGS="${LDFLAGS} -Wl,-rpath,${PREFIX}/lib/devkit/lib"

# OpenSSL records the build time in the "built on" string of libcrypto unless
# SOURCE_DATE_EPOCH is set, and rattler-build exports the current build time
# there. Pin it to the epoch the archive normalization uses.
export SOURCE_DATE_EPOCH=315532800

# OpenSSL's Configure and build machinery is Perl-based.
"${BUILD_PREFIX}/bin/perl" ./Configure \
  linux-x86_64 \
  --prefix="${PREFIX}" \
  --openssldir="${PREFIX}/lib/devkit/etc/ssl" \
  --libdir=lib/devkit/lib \
  --includedir="lib/devkit/include/openssl-${OPENSSL_VERSION}" \
  enable-legacy \
  shared \
  no-docs \
  no-zlib

make -j"${CPU_COUNT}"
make test
make install

# These Perl helpers would make the OpenSSL runtime pull in Perl. The channel
# needs the C libraries and the OpenSSL CLI here; Perl remains a build input.
rm -f "${PREFIX}/bin/c_rehash"
rm -rf "${PREFIX}/lib/devkit/etc/ssl/misc"

# OpenSSL looks for a single default PEM bundle beside its configuration file.
# The ca-certificates package owns the actual pinned bundle.
ln -s certs/ca-certificates.crt "${PREFIX}/lib/devkit/etc/ssl/cert.pem"

devkit-finalize-elf "${PREFIX}"

# Providers and engines link libcrypto from one directory up. libcrypto
# itself uses only the host runtime and locates modules via OpenSSL's paths.
patchelf --remove-rpath "${PREFIX}/lib/devkit/lib/libcrypto.so.3"
for module in "${PREFIX}/lib/devkit/lib/"{engines-3,ossl-modules}/*.so; do
  patchelf --set-rpath '$ORIGIN/..' "${module}"
done
