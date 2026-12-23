# Native environment and exported compiler paths

Perl's Config modules record the compiler and flags needed by later XS builds.
With separate build and host prefixes those paths referred to BUILD_PREFIX,
which host-prefix text relocation did not cover. Merging the native environments
lets upstream install its original Config modules and Conda relocate their
recorded tool paths. A second consumer Config generator is unnecessary.

Dirty builds use the seed-owned versioned compiler names. Creating new driver
aliases in the merged prefix would make them newly installed files and collect
them into Perl's payload. Pure-Perl execution does not require a compiler; XS
users install the matching compiler, Make and sysroot explicitly.

Linux Configure hints otherwise query host GCC and can discover host Berkeley DB
or libcrypt outside the selected sysroot. Supported discovery and preprocessor
overrides keep those probes on the same policy as compilation, preserving crypt
through channel libxcrypt without accidentally enabling host DBM libraries.

Configure records the build host's uname and the configure time in
`Config_heavy.pl` and in the comments of `config.h`; `perl.c` compiles
`__DATE__` and `__TIME__` into `PERL_BUILD_DATE`. Upstream `Configure` has no
`SOURCE_DATE_EPOCH` support and overwrites `-Dcf_time` and `-Dmyuname`, so the
recipe ships a `config.over` file, the documented override point that runs after
the probes and that Debian and Fedora use. `build.sh` appends `PERL_BUILD_DATE`
to the generated `config.h`, as Debian and OpenEmbedded do. The fixed epoch
matches the archive timestamp normalization.

Libxcrypt itself uses Perl to generate headers and symbol maps. The previous
bootstrap generation supplies that Perl, breaking the build cycle before the
current generation's Perl is built against channel libxcrypt. Both inputs belong
in the seed; current stage order and exact pins live in the manifests.
