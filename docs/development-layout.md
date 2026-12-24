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
upstreaming TODOs and generator versions. Do not introduce a shared staging
abstraction before channel coverage is complete.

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

The namespace maps the calling user to itself, not to root. The capabilities
kept for the bind mounts are dropped before the build command runs, so file
permission checks behave as they do outside the namespace. Only the calling uid
is mapped, so setuid or chown to uid 0 fails with EINVAL instead of EPERM;
libuv's test suite is patched to accept that, with a TODO to upstream the fix.

The fixed build prefix is also the install-time placeholder that rattler-build
records in `info/paths.json` and in text files. It is identical for every build,
so no post-build path rewriting is needed; `scripts/normalize-timestamps.py`
only normalizes timestamps.

## Runtime paths

Use build-system support for distinct build/install paths where available.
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

Document existing post-link exceptions in their recipes. The shared
`scripts/packaging/finalize-elf.py` computes paths to the private libdir only
for newly installed ELF files; installed dependency ownership records protect
build inputs. Installing a Conda package may substitute recorded prefixes, but
does not replace our RUNPATH policy with automatic patchelf relinking.

## Python bytecode

rattler-build compiles every new `.py` file that has no `.pyc` while packaging,
running `py_compile` on a temporary copy of the prefix, so the bytecode records
a random temporary path and the current time. A recipe that installs `.py` files
therefore ends its build script with
`scripts/packaging/normalize-python-install.py --python "${PREFIX}/bin/python" "${PREFIX}"`.
The script compiles the recipe's own sources in place, using the interpreter
that will run them and checked hash invalidation, so packaging finds every
`.pyc` and compiles nothing; files that installed packages own are left alone.
It also pins the install time in uv's `uv_cache.json` files and updates their
RECORD lines. Without it, two builds of the same recipe differ in every `.pyc`
file.

## Bootstrap compatibility

Seed GNU libgcc remains in public `lib`, while channel LLVM-libgcc installs in
private `lib/devkit/lib`. These packages no longer collide, so the dirty libgcc
metadata-only replacement and seed-version variant generator are removed. Seed
tools can use GNU's runtime; rebuilt tools select the private runtime. Identical
SONAMEs still allow a process to reuse an already loaded runtime, so this is
directory separation, not guaranteed per-process runtime isolation.

Dirty library packages additionally provide public SONAME aliases needed by seed
tools' existing public RPATH entries. Do not expose unversioned linker `.so`
names or private metadata there. Include libc++/ABI aliases because seed tools
may load dirty C++ dependencies through a public runtime alias. Never alias
LLVM's `libgcc_s.so.1` over seed GNU libgcc. Result/selfhost omit these
compatibility aliases and contain no GNU libgcc/libstdcxx package.

Imported sysroot/data and language toolchain trees keep their upstream layouts
without exposing ordinary channel C/C++ development interfaces.

## Validation

`scripts/packaging/check-package.py` checks package-owned installed files and
ELF properties. It rejects public development interfaces, public runtime DSOs,
DT_RPATH, absolute/escaping runtime paths, unresolved `NEEDED` entries, invalid
private links and ELF files placed in development metadata directories. The
`NEEDED` audit resolves each entry through the ELF's RUNPATH and the sysroot
library directories; the virtual DSOs, the loader and the host glibc are allowed
by name because a package test does not install the sysroot. Dirty tests
explicitly allow public SONAME symlinks to private runtime libraries; normal
tests do not. Imported binaries retain their existing `--skip-runpath-check`
exceptions.

Bootstrap recipes are built with package tests skipped. Run all installed recipe
tests after selfhost completes; earlier stages receive stage closure and runtime
smoke checks. Ordinary packages run their installed tests immediately. Test
actual pkg-config/CMake consumers with channel pkgconf, host-default discovery,
and relative RUNPATH after installation at a different prefix. Unit and render
checks alone do not establish that the whole bootstrap works.
