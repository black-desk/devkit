# Minimal compiler for the bootstrap closure

`clang-minimal` is the compiler the bootstrap closure builds with. It is the
same LLVM, Clang and LLD as `clang`, built from the shared `../clang/build.sh`,
with three deliberate differences:

- X86 is the only target. No recipe cross-compiles; the other backends serve
  only the published `clang`.
- No libxml2 and no zstd. LLVM needs the first for Windows manifests only and
  the second for compressed debug sections in its own tools.
- No compiler-rt runtimes. They belong to the published compiler and are never
  needed from a build tool.

It is a content package: everything is installed under
`lib/devkit/libexec/clang-minimal` with upstream names, nothing is on the public
PATH and there is no activation script. Build scripts of the closure prepend the
directory inside the build process only:

```bash
DEVKIT_TOOLCHAIN="${BUILD_PREFIX}/lib/devkit/libexec/clang-minimal/bin"
```

The seed still installs its tools into `bin/`; `SYSROOT_TRIPLET` tells the two
cases apart. `clang.cfg` is the configuration of `clang` with paths relative to
`libexec`. The tests compile C and C++ probes with an explicit PATH and
configuration, and check in reverse that nothing leaked onto the public PATH,
that X86 is the only registered target and that no shipped ELF needs libxml2.

The rationale and the measured cost are in `docs/maintenance-plan.md`, phase 2.
The full `clang` remains the package users install; no feature is removed from
it.
