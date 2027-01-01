# Upstream tests

The recipe runs Bash's `make check` against the build-tree shell. Upstream's
`tests/run-all` prints differences from the expected output and exits with
status zero even when individual tests differ. Check the log when investigating
the suite. The installed-package smoke test and ELF audit run separately.

The initial local build of Bash 5.3 showed the following differences:

- The build ran without a controlling terminal. `read2.sub`, `read7.sub`,
  `test.tests` and `vredir8.sub` could not open `/dev/tty`. For example,
  `read -t 1 a < /dev/tty` failed at redirection before exercising the timeout.
  Use a controlling pseudo-terminal when reproducing these cases.
- The host lacked the `zh_TW.big5` locale. `glob2.sub` sets `LC_ALL` to that
  locale to check globbing and escaping with multibyte Big5 input. Use a host
  with the Big5 locale generated when reproducing this test.
- `printf7.sub` reported `Value too large for defined data type` for an
  out-of-range precision where the expected output was `XY`. `run-varenv` showed
  extra ignored `SIGXFSZ` traps. These differences still need diagnosis.

The installed-package test passed, including the Readline binding smoke test.
