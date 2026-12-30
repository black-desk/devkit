# Maintenance plan

This document tracks unfinished work and the evidence needed to finish it.
Current build, verification and publication behavior is documented in
[Package CI](package-ci.md). Packaging and installation policy lives in
[Development layout](development-layout.md).

## Verify the published channel

- After [PR #68](https://github.com/black-desk/devkit/pull/68) lands and main
  publishes successfully, run the manual reproducibility audit across all
  recipes. Check the report for payload and runtime dependency differences,
  missing archives and build failures, and check the fingerprint table against
  repodata. Audit the new generation after publication so the recipes and
  archives describe the same build method.
- The last recorded full audit rebuilt 98 recipes and found one difference. The
  `uv` rebuild inherited the runner's 57-bit address layout in vendored
  jemalloc. The recipe now pins the address width and hugepage size. Focused
  audits verified the fix, but predate the current closure and cache workflow.
  Use the next full audit to check the published result.
  [Full audit](https://github.com/black-desk/devkit/actions/runs/51745315859)
- Confirm the first main run after #68 imports matching PR archives and
  reproducibility records. Check a closure slot that reaches its deadline and
  confirm the next slot can replay completed builds from the uploaded cache.
  Refresh `scripts/bootstrap-estimates.json` using measured durations from the
  current closure, including upstream suites where enabled. Separate time spent
  building from time spent taking cached archives.
- Measure how much CI time goes to repeated solves and installed-package tests.
  PRs currently schedule all recipes and only prune individual builds through
  their input fingerprints. To skip tests, first define a test input fingerprint
  that covers the package under test, the installed test dependency closure, and
  the test definitions and files. A build fingerprint omits that environment.

## Package build and test tools

- Package Bash. Patch upstream Bash shebangs that hardcode the interpreter to
  use `#!/usr/bin/env bash`, and review explicit interpreter calls separately.
  Allow the host's `/usr/bin/env` and put the channel's Bash on the build and
  test `PATH`.
- Package coreutils, grep, sed, findutils, diffutils and an awk implementation
  that provides `awk`. Omit `env` from the coreutils output. Declare the tools
  where builds and installed-package tests use them.
- Package Meson with the existing channel Python and use it to build pkgconf and
  GLib.
- Package `rattler-build` for running builds and tests with the channel's tool.
  Treat a Pixi package as a separate task.

Use the upstream standalone micromamba for first installs and the Pixi
environment's mamba for the CI closure install check.

## Build CPython from source

- Build CPython with the channel compiler and use the channel's libraries for
  its extensions. Decide how to use an already published Python as a build input
  if the new recipe needs a bootstrap interpreter.
- Patch upstream installation rules to place the headers and standard library in
  the private devkit layout. Apply the `$ORIGIN` RUNPATH policy to `libpython`.
  Keep the existing runtime, virtualenv, pip and uv tests.
- Measure the upstream suite and decide whether to run it inside the build or in
  an independent test job.
- Decide during this work whether to split the interpreter and standard library
  into separate packages, and where the bytecode normalizer belongs if they
  split.

## Package vendored libraries

Package the Lua library used by `yazi` and the jemalloc used by `yazi`, `uv` and
`difftastic`. Use the existing build hooks documented beside
`recipes/yazi/build.sh`. Verify that the shared Lua package preserves the
deterministic source ordering, and move jemalloc's address-width and hugepage
settings into its own recipe. Preserve the symbol prefix expected by the Rust
bindings and arrange `yazi`'s allocator configuration when linking the packaged
library.

## Channel metadata and retirement

- Define how to retire packages in the published channel. The planner already
  accepts explicit entries in `retired-packages.json`. The remaining work is to
  handle remote removal and compatibility for consumers of the retired names.
  Review exact pins before retiring older package versions.
- Record publication provenance beyond the fingerprint table and uploaded
  archive list. Keep the recipe revision, the channel generation and enough
  information about the solved build inputs and selected outputs to trace a
  release.

## Deferred work

- Add per-recipe resume support when a single build approaches the job budget.
  This also makes it possible to revisit Rust from source. Stage-two `rustc`
  needs a matching LLVM major version and has been estimated at four to six
  hours.
- Build Node.js from source after CPython. Measure the test suite and schedule
  it separately if needed to fit the job budget.
- Enable warnings as errors for channel builds after the CPython migration.
  Resolve the Clang warnings from flags that reach compilation steps where they
  have no effect.
- Submit the local reproducibility patches for Neovim's generators and the libuv
  user-namespace test adjustments upstream. The patch headers record the
  behavior each change addresses.
