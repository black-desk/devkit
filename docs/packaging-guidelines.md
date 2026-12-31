# Packaging guidelines

- Write single-use values directly in the recipe. Reserve `context` for values
  used in multiple places.
- Fetch pinned sources from upstream. Vendor upstream source files only when
  necessary.
- Use numbered `.patch` files in recipe application order, such as
  `0001-fix-install-path.patch`. Use `git format-patch` format with the author,
  date, subject and a commit message explaining the change.
- During recipe review, record patches worth submitting upstream in
  [upstream-patches.txt](upstream-patches.txt), one repository-relative path per
  line.
- Use `install` with an explicit mode when installing files directly.
- Set `build.dynamic_linking.binary_relocation: false` for every package output,
  including noarch outputs. This preserves the package's ELF RUNPATH.
- Package shared build and test helpers and declare them in recipe requirements.
  Keep `scripts/` for repository and CI orchestration.
- Put channel-wide build policy in packaged helpers and explain it there. A
  recipe that uses the helper defaults can rely on that explanation.
- Keep recipes and build scripts focused on package-specific steps. Explain each
  non-obvious departure from the upstream build, test or install flow beside the
  setting. Name the upstream behavior, dependency or failure that calls for it.
- Use `devkit-cmake-env` for CMake package configuration.
- Use `devkit-finalize-elf` after installation for executables in `bin` and
  shared objects in `lib/devkit/lib` that need the private library directory.
  Set RUNPATH for private helpers and plugins in the recipe.
- Set `LD_LIBRARY_PATH` in the recipe only for the build commands that need it.
  Use a command-scoped assignment and never `export` it. Name the libraries
  those commands need in a nearby comment.
- Omit installed RUNPATH on libraries that use only the host runtime.
- Use `devkit-check-package --check-redundant-runpath` to reject duplicate and
  unused RUNPATH entries. Executables in `bin` may keep the standard RUNPATH
  even when unused. Document paths used to load plugins at runtime and exempt
  individual entries with `--allow-unused-runpath`.
- For build-time `.pc` lookup, declare `pkgconf` and source its
  `lib/devkit/share/devkit/pkg-config-env.sh` from the build prefix.
- When testing a channel package's `.pc` files, set `PKG_CONFIG_LIBDIR` to the
  test prefix's metadata directory and clear `PKG_CONFIG_PATH`.
- Put installed-package test commands in `test.sh` beside the recipe. For
  recipes with multiple package outputs, give each output its own script. Keep
  test dependencies and `package_contents` checks in the recipe.
- List the test script and its fixtures under `tests[].files.recipe` and invoke
  it with `bash test.sh`. Pass a test name when groups need separate dependency
  environments. Keep upstream build-tree tests in the build script.
- Test scripts and fixtures installed under `etc/conda/test-files/` are package
  payload. Increase the build number of a published version when they change.
