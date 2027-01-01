# Upstream test coverage

The build runs upstream `make check`, including the shell tests, gnulib tests
and test inventory check. Upstream additionally runs its DejaGnu suites for
`find`, `locate` and `xargs` when `runtest` is available. The current build
environment lacks DejaGnu and Expect, so upstream reports
`WARNING: could not find 'runtest'` and skips those suites.

The installed-package smoke test checks null-delimited `find` and `xargs`
output, then runs `updatedb` and `locate` against the default database in a
fresh prefix.
