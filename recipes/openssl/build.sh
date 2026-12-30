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

# Preserve relocatable DT_RUNPATH; package tests run without loader overrides.
# Post-link exception: OpenSSL uses common link flags for the CLI, libraries and provider modules at different installation depths.
# TODO: replace with target-specific upstream install/relink support.
devkit-finalize-elf "${PREFIX}"
