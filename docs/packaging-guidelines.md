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
- Use `devkit-cmake-env` for CMake package configuration. Specify the installed
  RUNPATH in the recipe.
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
