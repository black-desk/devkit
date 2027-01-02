# Packaging guidelines

- Write single-use values directly in the recipe. Reserve `context` for values
  used in multiple places.
- Fetch sources from upstream. Pin archives with SHA-256 and Git sources with a
  full commit hash. If a pinned commit corresponds to an upstream release,
  record the release version or tag in a comment beside the pin.
- Package reusable dependencies separately and declare them in recipes. Do not
  vendor source files or build bundled copies of those dependencies. Explain any
  unavoidable exception beside the recipe setting.
- Provide upstream features, tools and documentation as fully as practical.
  Include features independently of their current use by other channel packages.
  Document concrete blockers and resulting omissions beside the recipe.
- Use numbered `.patch` files in recipe application order, such as
  `0001-fix-install-path.patch`. Use `git format-patch` format with the author,
  date, subject and a commit message explaining the change.
- Use a focused patch when a known failure requires skipping an upstream test.
  Record the observed failure, its cause and the affected conditions in the
  patch message. Limit the skip to those conditions where possible.
- During recipe review, record patches worth submitting upstream in
  [upstream-patches.txt](upstream-patches.txt), one repository-relative path per
  line.
- Use `install` with an explicit mode when installing files directly.
- Stage every file-producing output before handing it to Rattler-Build. Keep
  `PREFIX` as the configured install prefix. Install with `DESTDIR` or write
  files directly under `DEVKIT_INSTALL_PREFIX`. Make post-install changes in
  that tree and call `devkit_finish_install` as the last build step. See
  [Staged installation](development-layout.md#staged-installation).
- Set `build.dynamic_linking.binary_relocation: false` for every package output,
  including noarch outputs. For ELF files, this disables automatic relinking and
  preserves the configured RUNPATH.
- Package shared build and test helpers and declare them in recipe requirements.
  Keep `scripts/` for repository and CI orchestration.
- Declare channel tools in build requirements, in the test group's requirements,
  or in runtime requirements according to where they are used. Use
  `#!/usr/bin/env bash` for Bash scripts so the active environment selects the
  interpreter. The host provides `/usr/bin/env`.
- Put channel-wide build policy in packaged helpers and explain it there. A
  recipe that uses the helper defaults can rely on that explanation.
- Keep recipes and build scripts focused on package-specific steps. Explain each
  non-obvious departure from the upstream build, test or install flow beside the
  setting. Name the upstream behavior, dependency or failure that calls for it.
- Use `devkit-cmake-env` for CMake package configuration. CMake generates
  build-tree RUNPATH from known shared library locations. The helper adds the
  channel library directory because CMake's ABI probe classifies it as implicit
  and omits it. Override `CMAKE_BUILD_RPATH` only for a documented package need.
- Use `devkit-finalize-elf` after installation to set the standard RUNPATH on
  newly installed dynamic executables directly in `bin` and shared objects
  directly in `lib/devkit/lib`. Set any RUNPATH needed by private helpers and
  plugins in the recipe. Leave `CMAKE_INSTALL_RPATH` unset by default. It sets a
  project-wide default for targets. The finalizer sets RUNPATH based on each ELF
  file's final installation directory. Use `CMAKE_INSTALL_RPATH` only for a
  documented package-specific exception outside the finalizer's scope.
- Rely on the build system's automatic library lookup for build-tree programs,
  such as CMake's generated build-tree RUNPATH. Configure extra directories
  through the build system when its defaults are insufficient. If a command
  still needs an extra directory, set `LD_LIBRARY_PATH` on that command. Use a
  command-scoped assignment, never `export` it, and name the libraries in a
  nearby comment.
- Use `devkit-check-package --check-redundant-runpath` to reject duplicate and
  unused RUNPATH entries. Any installed executable or shared object may have one
  `$ORIGIN`-relative entry that resolves to `lib/devkit/lib` in the prefix, even
  when unused. Document paths used to load plugins at runtime and exempt
  individual entries with `--allow-unused-runpath`.
- For build-time `.pc` lookup, declare `pkgconf` and source its
  `lib/devkit/share/devkit/pkg-config-env.sh` from the build prefix.
- For tests that use `pkg-config`, set `PKG_CONFIG_LIBDIR` to the test prefix's
  metadata directory and clear `PKG_CONFIG_PATH`.
- Skip standalone probes of library development interfaces, including tests that
  compile a sample consumer or query development metadata. The channel
  distributes tools, and CI rebuilds affected consumers when their library
  inputs change. Keep upstream tests and installed-package audits.
- Put installed-package test commands in `test.sh` beside the recipe. For
  recipes with multiple package outputs, give each output its own script. Keep
  test dependencies and `package_contents` checks in the recipe.
- List the test script and its fixtures under `tests[].files.recipe` and invoke
  it with `bash test.sh`. Pass a test name when groups need separate dependency
  environments. Keep upstream build-tree tests in the build script.
- Increase the build number of a published version when its payload or declared
  runtime dependencies change. Test scripts and fixtures installed under
  `etc/conda/test-files/` are part of the payload.
