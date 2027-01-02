# Installation layout and host-default discovery

The Conda environment root remains the installation prefix. Executables are
installed in `bin`; other configurable directories live under `lib/devkit`:

```text
<prefix>/bin/
<prefix>/lib/devkit/lib/                         # runtime DSOs and linker files
<prefix>/lib/devkit/lib/pkgconfig/
<prefix>/lib/devkit/lib/cmake/<package>/
<prefix>/lib/devkit/include/<package>-<version>/
<prefix>/lib/devkit/share/
<prefix>/lib/devkit/libexec/<package>/bin/        # development query helpers
<prefix>/lib/devkit/etc/
<prefix>/lib/devkit/var/
```

Configure upstream install directories directly, keeping `CMAKE_INSTALL_PREFIX`
(or `--prefix`) at the environment root and bindir public. Shared and static
libraries use the same private libdir. Let upstream generate its pkg-config and
CMake configuration from those directories, preserving generated dependencies.
Do not move these metadata files merely to give them a private location.

When an upstream interface is insufficient, add a focused source patch for its
installation rules or metadata templates and pass the new option from the
recipe. Do not move headers/helpers or rewrite installed pkg-config/CMake files
to compensate. Keep patches recipe-owned, retain upstream defaults and record
upstreaming TODOs and generator versions.

Header directories retain upstream internal hierarchy beneath their versioned
root. Consumers obtain the exact include path from generated metadata rather
than adding a broad include directory. Preserve upstream `Libs`, `Libs.private`,
`Requires` and `Requires.private`, including transitive public header
requirements; do not replace generated dependencies with a manual list.

Libraries declare ABI `run_exports`. Consumers declare direct requirements
rather than expanding a solved dependency closure into recipe metadata. Compiler
resource headers, imported sysroots and language-runtime internal trees serve
their own interfaces and are deliberate exceptions to ordinary header isolation.
Recipe-specific directory constraints belong with the recipe.

## Default tools use the host

Adding public `bin` to PATH must not opt ordinary projects into channel
libraries. CMake derives public search prefixes from PATH, and those prefixes
contain no public development interfaces. pkgconf retains an explicit list of
host pkg-config directories instead of its own prefix-based defaults.

Development query helpers live in private libexec directories, off PATH.
Consumers use explicit paths or build-local PATH additions; activation must not
expose them globally. Preserve upstream query interfaces and generated
dependency lists. CMake's own public module-directory exception is explained
[beside its recipe](../recipes/cmake/README.md).

Channel builds opt in with `CMAKE_PREFIX_PATH=<prefix>/lib/devkit`,
`PKG_CONFIG_LIBDIR=<prefix>/lib/devkit/lib/pkgconfig`, and the explicit compiler
configuration in `lib/devkit/share/devkit/clang.cfg`. Native pkg-config metadata
retains the environment root as `prefix`; consumers must not request pkgconf's
`--define-prefix`, which would incorrectly reinterpret the private metadata
location as the environment root. Conda performs recorded text-prefix
substitution at installation, including the upstream-generated metadata.

## Build paths

Every package is built in a fixed absolute path. `scripts/build-package.sh` runs
the build through `scripts/build-in-namespace.sh` in a user + mount namespace,
with the real output directory bind-mounted at `/tmp/devkit-build/out` and
`--no-build-id`. The build directory is therefore
`/tmp/devkit-build/out/bld/rattler-build_<recipe>` for every build, so the
compiler sees the same `SOURCE_FILENAME` and the same build prefix. The real
output directory is only the export target; its path does not enter the package.
A per-build work directory backs the bind mount, so concurrent builds of the
same recipe do not collide. The workflow enables the namespace on Ubuntu 24.04
with `sysctl -w kernel.apparmor_restrict_unprivileged_userns=0`.

The Rattler-Build release locked in Pixi runs Git maintenance in the foreground
when fetching sources. Maintenance finishes before the subsequent local clone
hard-links files from the cache.

The namespace maps the calling user to itself, not to root. The capabilities
kept for the bind mounts are dropped before the build command runs, so file
permission checks behave as they do outside the namespace. Only the calling uid
is mapped, so setuid or chown to uid 0 fails with EINVAL instead of EPERM;
libuv's test suite is patched to accept that, with a TODO to upstream the fix.

The fixed build prefix is also the install-time placeholder that rattler-build
records in `info/paths.json` and in text files. It is identical for every build,
so no post-build path rewriting is needed; `scripts/normalize-timestamps.py`
only normalizes timestamps.

## Staged installation

Every recipe that installs files builds and tests against its normal dependency
prefixes. Its install steps write to a clean tree under the build directory. Use
`DESTDIR` with the build system's install target. Use `DEVKIT_INSTALL_PREFIX`
for direct file installation and post-install edits, including ELF finalization.
Configure the project with `PREFIX` so generated metadata refers to its
installed location.

At the end of the build, `devkit_finish_install` copies the staged files into
`PREFIX` and gives Rattler-Build an explicit file list. Rattler-Build reads
package files from the host prefix and normally omits paths owned by installed
dependencies. The explicit list includes the newly built files when an older
build of the same package supplied part of the bootstrap environment. The
handoff replaces directory entries and preserves the inodes of files that
running processes or the package cache still reference. It acts on one file at a
time, after recipe commands have finished using the dependency environment.

## Runtime paths

Rely on the build system's automatic library lookup for build-tree programs.
CMake derives a build-tree RUNPATH from known shared library locations.
`devkit-cmake-env` adds the channel library directory, which CMake otherwise
omits when its ABI probe records it as an implicit link directory.

Installed ELF uses DT_RUNPATH with paths relative to `$ORIGIN`; automatic
rattler-build binary relocation remains disabled so it cannot convert RUNPATH to
DT_RPATH. That setting controls relinking only: prefix substitution from
`info/paths.json` at installation time is separate and stays enabled, because
binaries such as `make` embed their build-time `LOCALEDIR`. A public executable
typically uses `$ORIGIN/../lib/devkit/lib`; a library in the private libdir uses
`$ORIGIN`. Private helpers and plugins need paths appropriate to their actual
depth. Symlinked executables require the executable's real installation
location; shared objects loaded through aliases can use the alias directory as
ORIGIN.

Document package-specific RUNPATH requirements in their recipes.
`devkit-finalize-elf` sets `$ORIGIN/../lib/devkit/lib` for dynamic executables
directly in `bin` and `$ORIGIN` for shared objects directly in `lib/devkit/lib`.
Recipes handle other locations, including `libexec` and plugin directories.
Libraries that only use the host runtime can omit RUNPATH or keep a relative
entry pointing to the channel library directory.

`devkit-check-package --check-redundant-runpath` reports duplicate directories
after resolving aliases and entries that supply no direct dependency in search
order. A relative entry that resolves to the prefix's `lib/devkit/lib` is
allowed even when unused. An ELF may also load a plugin at runtime. Pass a
package-relative file and the literal RUNPATH entry as one argument, for example
`--allow-unused-runpath 'lib/devkit/lib/libfoo.so.1=$ORIGIN/plugins'`. This can
cover a plugin directory absent from the test prefix. Duplicate directories and
invalid paths still fail the audit.

## Packaging helpers

Recipes declare shared packaging helpers as dependencies so the build and test
environments record which versions they use.

- `devkit-install` provides `install-env.sh`. Source it from the build prefix
  and call `devkit_start_install` for `DEVKIT_DESTDIR` and
  `DEVKIT_INSTALL_PREFIX`. Finish the recipe with `devkit_finish_install`. The
  closure builds this helper first using the preceding generation's shell
  utilities.
- `devkit-clang-env` supplies the channel compiler and LLVM tool paths to build
  scripts that source `lib/devkit/share/devkit/clang-env.sh` from their build
  prefix. Recipes declare the helper alongside their compiler and sysroot
  dependencies. Sourcing the helper exports the channel compiler, LLVM tools and
  sysroot, and checks that Clang, LLD and the sysroot are available. It also
  exports default `CFLAGS`, `CXXFLAGS`, `CPPFLAGS`, `ASMFLAGS` and `LDFLAGS`.
  Recipes adjust the flags after sourcing the helper. The helper exports
  `SYSROOT_TRIPLET` and defaults it to `x86_64-pc-linux-gnu` when the recipe
  supplies no variant value. The default flags load the channel Clang
  configuration, and `LDFLAGS` adds the host dependency library paths. Recipes
  that need a different Clang configuration set their own flags after sourcing
  the helper. The closure installs the helper before its first consumer,
  `llvm-libgcc`, using the preceding generation's shell utilities.
- `devkit-cmake-env` provides CMake configure functions. Source `cmake-env.sh`
  from the same directory after `clang-env.sh`. The configure function uses
  CMake's environment variables for the generator, build type and install
  prefix, and passes the common cache options before the recipe's arguments.
  CMake reads the compiler paths and flags from the environment when configuring
  a fresh build tree. Use `devkit_cmake_configure_package` for the channel's
  GNUInstallDirs layout and `devkit_cmake_configure` for projects with their own
  layout. Set project-specific options in the recipe. Use `devkit_cmake_install`
  to run `cmake --install` with the staging `DESTDIR`. CMake's library, header
  and package discovery defaults to the sysroot and host dependency prefix.
  Recipes can override `CMAKE_FIND_ROOT_PATH` to change the search roots.
  Program lookup follows its own CMake settings. The C, C++ and assembly
  compiler targets use the triplet exported by `clang-env.sh`. CMake defaults to
  the C compiler driver for assembly.
- `pkgconf` ships `lib/devkit/share/devkit/pkg-config-env.sh`. Sourcing it sets
  `PKG_CONFIG` to the build prefix's `pkg-config`, sets `PKG_CONFIG_LIBDIR` to
  the host prefix's devkit metadata directory and clears `PKG_CONFIG_PATH`. Set
  `PKG_CONFIG_PATH` after sourcing when a build needs extra directories.
- `devkit-finalize-elf` sets the RUNPATH of newly installed ELF files. It is a C
  program built with the channel compiler and declares `patchelf`; the closure's
  recipes run it before Python exists in the channel. Before it was a package,
  every one of its users took `patchelf` and, when it was still Python, the
  interpreter from the CI environment without declaring either. The closure
  builds `patchelf` before the finalizer. It gives its own installed binary the
  relocatable RUNPATH with the build-tree copy of itself, because the finalizer
  does not exist yet when it is built. Three patchelf test fixtures depend on
  GNU ld or GNU objcopy behavior. The recipe omits those cases through source
  patches and requires `make check` to succeed. The finalizer operates on the
  recipe's staging tree before it is copied into the host prefix.
- `devkit-check-package` audits a package's files or a completed prefix. It is a
  Perl script that parses the ELF dynamic section itself, so the test
  environment needs neither Python nor binutils; the earlier script ran the
  runner's `readelf`. ELF files of another class or byte order, such as the
  PowerPC objects Go ships as test data, have no dynamic section to audit and
  pass, as they did under `readelf`. Recipes list it under the audit test's
  requirements, so a change to the policy re-tests the published packages
  instead of rebuilding them. `check-result.sh` runs the same script from the
  checkout with the closure's Perl.
- The Python bytecode normalizer `devkit-normalize-python-install` ships inside
  the `python` package instead of being a package of its own: every recipe that
  installs Python code has Python as a dependency already, and a package of its
  own would have to declare an interpreter, which closes the cycle `python` ->
  helper -> `python` in the planner's graph. The script is a local source of the
  python recipe; the recipe installs it beside the interpreter and runs it with
  the interpreter it just built.

The closure builds its helpers before their first consumer so the iteration can
resolve them from the working channel.

## Python bytecode

rattler-build compiles every new `.py` file that has no `.pyc` while packaging,
running `py_compile` on a temporary copy of the prefix, so the bytecode records
a random temporary path and the current time. A recipe that installs `.py` files
therefore ends its build script with
`devkit-normalize-python-install --python "${PREFIX}/bin/python" --installed-prefix "${PREFIX}" "${DEVKIT_INSTALL_PREFIX}"`.
The script compiles the recipe's own sources in place, using the interpreter
that will run them, the final source path, and checked hash invalidation. It
also fixes staging paths in uv tool metadata and CPython's sysconfig data, pins
the install time in uv's `uv_cache.json`, and updates hashes in the wheel RECORD
files.

## Bootstrap compatibility

The closure starts from the published channel. LLVM-libgcc and libc++ install
their compatibility aliases under `lib/devkit/lib`. A process can reuse an
already loaded runtime with the same SONAME, even if the GNU and LLVM files live
in different directories. The audit retains support for public SONAME aliases
when it checks archived seed-era packages with the explicit compatibility flag.

Imported sysroot/data and language toolchain trees keep their upstream layouts
without exposing ordinary channel C/C++ development interfaces.

## Validation

The `devkit-check-package` package checks package-owned installed files,
including non-ASCII paths in `conda-meta`, and ELF properties. It rejects public
development interfaces, public runtime DSOs, DT_RPATH, absolute/escaping runtime
paths, unresolved `NEEDED` entries, dangling symbolic links, invalid private
links and ELF files placed in development metadata directories. The symbolic
link check resolves targets in the installed environment so links into installed
dependencies can pass. The `NEEDED` audit resolves each entry through the ELF's
RUNPATH and the sysroot library directories; the virtual DSOs, the loader and
the host glibc are allowed by name because a package test does not install the
sysroot. Dirty tests explicitly allow public SONAME symlinks to private runtime
libraries; normal tests do not. Imported binaries retain their existing
`--skip-runpath-check` exceptions.

Bootstrap recipes are built with package tests skipped. Run all installed recipe
tests after the closure converges; the closure builds receive stage closure and
runtime smoke checks. Ordinary packages run their installed tests immediately.
Test actual pkg-config/CMake consumers with channel pkgconf, host-default
discovery, and relative RUNPATH after installation at a different prefix. Unit
and render checks alone do not establish that the whole bootstrap works.
