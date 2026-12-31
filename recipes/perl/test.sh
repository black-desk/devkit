#!/usr/bin/env bash
set -ex

case "${1-}" in
audit)
	devkit-check-package "${PREFIX}" --package "${PKG_NAME}" --check-redundant-runpath
	;;
runtime)
	test "$(command -v perl)" = "${PREFIX}/bin/perl"
	perl -v | grep -F "v${PKG_VERSION}"
	perl -e 'print "perl-ok\n"'
	test "$(perl -V:d_crypt)" = "d_crypt='define';"
	perl -e 'die "crypt unavailable" unless crypt("devkit", q{$6$devkit$}) =~ /^\$6\$devkit\$/;'
	readelf -d "${PREFIX}/bin/perl" | grep -F '[libcrypt.so.2]'
	perl -Mstrict -Mwarnings -e 'print "core-modules-ok\n"'
	test "$(perl -MConfig -e 'print $Config{cc}')" = "${PREFIX}/bin/clang"
	perl -MPOSIX -MSocket -MStorable -MTest::More -e 'print "dynamic-modules-ok\n"'
	perl -e 'print "$_\n" for @INC' | grep -F "${PREFIX}/lib/devkit/lib/perl5/${PKG_VERSION}/"
	test "$(perl -V:usethreads)" = "usethreads='define';"
	test "$(perl -V:userelocatableinc)" = "userelocatableinc='define';"
	test "$(perl -V:cf_by)" = "cf_by='black-desk';"
	# Conda relocates the original compiler/sysroot metadata at install.
	# Pure-Perl execution does not require these build tools to be installed.
	test "$(perl -V:sysroot)" = "sysroot='${PREFIX}/${SYSROOT_TRIPLET}/sysroot';"
	;;
xs)
	cd tests
	perl Makefile.PL
	make -j"${CPU_COUNT}"
	perl -Mblib -MDevkit::PrefixProbe -e 'die unless Devkit::PrefixProbe::answer() == 42; print "installed XS build OK\n";'
	;;
*)
	printf 'Unknown test: %s\n' "${1-}" >&2
	exit 2
	;;
esac
