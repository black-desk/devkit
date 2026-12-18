# Minimal CMake for the bootstrap closure

`cmake-minimal` is the build tool of the bootstrap closure. It is the same CMake
source as `cmake`, built from the shared `../cmake/build.sh` with the upstream
`./bootstrap` and bundled third-party libraries, so it needs nothing but `make`
and `clang-minimal`. That removes the `cmake` <-> `ninja` cycle and every
library the published `cmake` links.

It is a content package: everything is installed under
`lib/devkit/libexec/cmake-minimal` with upstream names, nothing is on the public
PATH and there is no activation script. Build scripts prepend the directory
inside the build process only:

```bash
DEVKIT_CMAKE_BIN="${BUILD_PREFIX}/lib/devkit/libexec/cmake-minimal/bin"
```

The seed still installs its tools into `bin/`; `SYSROOT_TRIPLET` tells the two
cases apart.

## What the bootstrap build leaves out

`./bootstrap` produces `cmake`, `ctest` and `cpack` without the curses frontend,
the debugger and the external archive and network backends. Its libraries are
bundled, so no channel package is needed at run time. OpenSSL is disabled in
the bundled curl and libarchive: the build tool needs no TLS, and the configure
would otherwise adopt a host OpenSSL and link it into the installed binaries.
The tests compile one project with the `Unix Makefiles` and `Ninja` generators
and check in reverse that nothing is on the public PATH and that no shipped ELF
needs a channel library.

The bootstrap Makefile writes `LDFLAGS` verbatim, where make would expand
`$ORIGIN`. The relocatable RUNPATH is therefore set with `patchelf` after the
installation instead of at link time.

The rationale and the measured cost are in `docs/maintenance-plan.md`, phase 2.
The full `cmake` remains the package users install.
