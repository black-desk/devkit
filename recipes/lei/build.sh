#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

private="${PREFIX}/lib/devkit/lib/perl-tools/lei"
staged_private="${DEVKIT_DESTDIR}${private}"
export PERL5LIB="${staged_private}/lib/perl5"
mkdir -p "${SRC_DIR}/licenses"
for module in DBI DBD-SQLite Devel-Leak Search-Xapian MIME-Base32 Test-Needs Test-Warnings URI Email-Address-XS Socket-MsgHdr; do
  (
    cd "${SRC_DIR}/cpan/${module}"
    # Use the merged-prefix Perl Config unchanged, including its Clang setup.
    perl Makefile.PL INSTALL_BASE="${private}" \
      XAPIAN_CONFIG="${PREFIX}/lib/devkit/libexec/xapian/bin/xapian-config"
    make -j"${CPU_COUNT}"
    if [[ "${module}" == Search-Xapian ]]; then
      # The XS tests load the channel's libxapian and libc++ runtime.
      LD_LIBRARY_PATH="${PREFIX}/lib/devkit/lib" make test
    else
      make test
    fi
    make DESTDIR="${DEVKIT_DESTDIR}" install
    mkdir -p "${SRC_DIR}/licenses/${module}"
    find . -maxdepth 1 -type f \( -iname '*license*' -o -iname '*copying*' -o -iname '*artistic*' -o -name README \) \
      -exec cp '{}' "${SRC_DIR}/licenses/${module}/" \;
  )
done
perl Makefile.PL INSTALL_BASE="${private}"
make -j"${CPU_COUNT}"
make DESTDIR="${DEVKIT_DESTDIR}" install
# MakeMaker appends the install time to perllocal.pod for every module, so the
# file differs from build to build. Debian's Perl policy drops it as well; it
# only documents local installs and nothing reads it.
find "${staged_private}" -name perllocal.pod -delete

# The public package promises lei; server commands remain private.
mkdir -p "${DEVKIT_INSTALL_PREFIX}/bin"
sed "1c\\#!${PREFIX}/bin/perl" "${RECIPE_DIR}/lei" >"${DEVKIT_INSTALL_PREFIX}/bin/lei"
chmod 755 "${DEVKIT_INSTALL_PREFIX}/bin/lei"
cp COPYING "${SRC_DIR}/licenses/public-inbox-COPYING"

# Search::Xapian is the only bundled XS module that links channel libraries.
while IFS= read -r -d '' module; do
  relative="$(realpath --relative-to="$(dirname "${module}")" "${DEVKIT_INSTALL_PREFIX}/lib/devkit/lib")"
  # MakeMaker installs the XS module read-only. Restore its mode after editing.
  mode="$(stat -c '%a' "${module}")"
  chmod u+w "${module}"
  patch_status=0
  patchelf --set-rpath "\$ORIGIN/${relative}" "${module}" || patch_status=$?
  chmod "${mode}" "${module}"
  ((patch_status == 0)) || exit "${patch_status}"
done < <(find "${staged_private}/lib/perl5" -type f -path '*/auto/Search/Xapian/Xapian.so' -print0)
devkit_finish_install
