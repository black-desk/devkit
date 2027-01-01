#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

: "${PERL_VERSION:?rattler-build must provide PERL_VERSION}"

: "${BUILD_PREFIX:?}"
: "${PREFIX:?}"
# Keep compiler paths in the prefix tracked by Conda's text relocation.
test "${BUILD_PREFIX}" = "${PREFIX}"
# Configure probes and the build-tree Perl need the channel's libcrypt.
# Keep that loader path out of the linker flags inherited by XS modules.
build_library_path="${PREFIX}/lib/devkit/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
# Linux hints otherwise query /usr/bin/gcc and may discover host DB/crypt.
# Set the supported discovery overrides explicitly for both compiler variants.
PERL_LIBRARY_PATH="${PREFIX}/lib/devkit/lib ${SYSROOT}/lib64"
COMMON_CFLAGS="${CFLAGS} -I${PREFIX}/lib/devkit/include/libxcrypt-4.4.38"

PERL_CFLAGS="${COMMON_CFLAGS} -D_REENTRANT -D_GNU_SOURCE -fwrapv -fno-strict-aliasing -fstack-protector-strong -D_LARGEFILE_SOURCE -D_FILE_OFFSET_BITS=64"

# installstyle only selects lib versus lib/perl5; it is not a directory.
# Perl INSTALL documents .../ as relative to the interpreter directory.
# Keep relocatable @INC; Configure derives archlib/sitearch and install paths.
LD_LIBRARY_PATH="${build_library_path}" ./Configure \
  -de \
  -Dprefix="${PREFIX}" \
  -Duserelocatableinc \
  -Dinstallstyle=lib/perl5 \
  -Dprivlib=".../../lib/devkit/lib/perl5/${PERL_VERSION}" \
  -Dsitelib=".../../lib/devkit/lib/perl5/site_perl/${PERL_VERSION}" \
  -Dinstallusrbinperl=n \
  -Dusethreads \
  -Dinc_version_list=none \
  -Dcc="${CC}" \
  -Dcppstdin="${CC} ${PERL_CFLAGS} -E" \
  -Dcppminus=- \
  -Dcpprun="${CC} ${PERL_CFLAGS} -E" \
  -Dcpplast=- \
  -Dld="${CC}" \
  -Dar="${AR}" \
  -Dranlib="${RANLIB}" \
  -Dccflags="${PERL_CFLAGS}" \
  -Dldflags="${LDFLAGS}" \
  -Dlddlflags="-shared ${LDFLAGS}" \
  -Dcccdlflags="-fPIC" \
  -Dsysroot="${SYSROOT}" \
  -Dlibpth="${PERL_LIBRARY_PATH}" \
  -Dplibpth="${PERL_LIBRARY_PATH}" \
  -Dglibpth="${PERL_LIBRARY_PATH}" \
  -Dloclibpth="${PREFIX}/lib/devkit/lib" \
  -Dxlibpth=" " \
  -Dmalloctype='void *' \
  -Dfreetype=void \
  -Dmyhostname=devkit \
  -Dmydomain=.invalid \
  -Dperladmin=devkit@invalid \
  -Dcf_by=black-desk \
  -Dcf_email=devkit@invalid \
  -Dman1dir=none \
  -Dman3dir=none

# Perl embeds __DATE__ and __TIME__ in PERL_BUILD_DATE. config.over fixes the
# configure-time metadata; this fixes the compiled-in string the same way
# Debian and OpenEmbedded do. Configure has already generated config.h, and
# make does not regenerate it because it is newer than config_h.SH.
sed -i '$i #define PERL_BUILD_DATE "Jan  1 1980 00:00:00"' config.h

LD_LIBRARY_PATH="${build_library_path}" make -j"${CPU_COUNT}"

# GNU env 9.12 quotes values containing shell metacharacters, while Perl's
# environment tests expect the traditional raw format. Prefer the runner's
# /usr/bin/env for the selected tests while retaining channel compiler tools.
TEST_PATH="${BUILD_PREFIX}/bin:/usr/bin:/bin"
PATH="${TEST_PATH}" LD_LIBRARY_PATH="${build_library_path}" make test_harness \
  HARNESS_OPTIONS="j${CPU_COUNT}" \
  TEST_ARGS='op/magic.t op/tie.t ../lib/perl5db.t'

# Install the original Config modules. The merged prefix lets rattler-build
# record their tool paths for normal Conda prefix replacement on installation.
LD_LIBRARY_PATH="${build_library_path}" make DESTDIR="${DEVKIT_DESTDIR}" install -j"${CPU_COUNT}"

devkit-finalize-elf "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
