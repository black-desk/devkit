#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"

export CPPFLAGS=""
source "${BUILD_PREFIX}/lib/devkit/share/devkit/pkg-config-env.sh"

private="${PREFIX}/lib/devkit/lib/perl-tools/lei"
export PERL5LIB="${private}/lib/perl5"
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
    make install
    mkdir -p "${SRC_DIR}/licenses/${module}"
    find . -maxdepth 1 -type f \( -iname '*license*' -o -iname '*copying*' -o -iname '*artistic*' -o -name README \) \
      -exec cp '{}' "${SRC_DIR}/licenses/${module}/" \;
  )
done
perl Makefile.PL INSTALL_BASE="${private}"
make -j"${CPU_COUNT}"
make install
# MakeMaker appends the install time to perllocal.pod for every module, so the
# file differs from build to build. Debian's Perl policy drops it as well; it
# only documents local installs and nothing reads it.
find "${private}" -name perllocal.pod -delete

# The public package promises lei; server commands remain private.
mkdir -p "${PREFIX}/bin"
sed "1c\\#!${PREFIX}/bin/perl" "${RECIPE_DIR}/lei" >"${PREFIX}/bin/lei"
chmod 755 "${PREFIX}/bin/lei"
cp COPYING "${SRC_DIR}/licenses/public-inbox-COPYING"

# Search::Xapian is the only bundled XS module that links channel libraries.
while IFS= read -r -d '' module; do
  relative="$(realpath --relative-to="$(dirname "${module}")" "${PREFIX}/lib/devkit/lib")"
  # MakeMaker installs the XS module read-only. Restore its mode after editing.
  mode="$(stat -c '%a' "${module}")"
  chmod u+w "${module}"
  patch_status=0
  patchelf --set-rpath "\$ORIGIN/${relative}" "${module}" || patch_status=$?
  chmod "${mode}" "${module}"
  ((patch_status == 0)) || exit "${patch_status}"
done < <(find "${private}/lib/perl5" -type f -path '*/auto/Search/Xapian/Xapian.so' -print0)
