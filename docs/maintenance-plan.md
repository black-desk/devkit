# Maintenance plan

This document tracks unfinished work. See [Package CI](package-ci.md) for the
current workflow, [Development layout](development-layout.md) for shared policy
and [Recipe review](recipe-review.md) for open recipe findings.

## Package build and test tools

- Verify the first rebuild with the packaged shell utilities after the initial
  tool packages have been published. Check the closure's convergence and use the
  archive comparison to identify build-number bumps caused by changes in
  generated files.
- After GNU awk is published, declare it for MPFR and GNU awk themselves and
  migrate the CI tooling environment to it.
- Package `rattler-build` for channel builds and installed-package tests.

## Build CPython from source

- Build CPython with the channel compiler and use the channel's libraries for
  its extensions. Decide how to use an already published Python as a build input
  if the new recipe needs a bootstrap interpreter.
- Package SQLite for the `sqlite3` module covered by the current runtime test.
- Patch upstream installation rules to place the headers and standard library in
  the private devkit layout. Apply the `$ORIGIN` RUNPATH policy to `libpython`.
  Keep the existing runtime, virtualenv, pip and uv tests.
- Measure the upstream suite and decide whether to run it inside the build or in
  an independent test job.
- Decide during this work whether to split the interpreter and standard library
  into separate packages, and where the bytecode normalizer belongs if they
  split.
- After the CPython source build is working, package Meson with the channel
  Python and switch pkgconf and GLib to it.

Keep using the official Go binary distribution and the pinned Rust toolchain
installed by rustup.

## Verify the published channel

- After the next successful publication, run the full reproducibility audit.
  Compare payloads and runtime dependencies, and check the manifest against
  repodata. Include `uv` because the fix for host-dependent jemalloc output has
  only had focused validation.
  [Previous full audit](https://github.com/black-desk/devkit/actions/runs/51745315859)
- Confirm that a closure slot reaching its deadline uploads work that the next
  slot can reuse. Refresh `scripts/bootstrap-estimates.json` from current build
  and upstream test times. Track cache restores separately.
- Verify the first scheduled
  [channel snapshot](../.github/workflows/channel-snapshot.yml) by checking the
  part hashes and extracting the channel. Keep one or two verified recovery
  snapshots in GitHub Releases.

## Isolate package tests and builds

- Once the tools are available, run `rattler-build test` in a filesystem
  sandbox. Give it the test prefix and the allowed host files, including
  `/usr/bin/env` and the glibc loader and libraries. Keep network access
  available. Verify that tests can use declared tools and fail when they try to
  read a masked host file.
- Apply the same approach to recipe builds after the test boundary is working.
  Identify the remaining build-only tools by running with that boundary.
- Measure time spent solving and running installed-package tests. Use the
  test-environment solve from
  [rattler-build PR #3055](https://github.com/prefix-dev/rattler-build/pull/3055)
  once available. Fingerprint the tested archive, installed test dependencies
  and test definitions before reusing a previous result.
- Preserve changes to archived test requirements when publishing. A rebuilt
  candidate carries them in `info/tests/tests.yaml`. Publication retains the
  previous archive when its installed files and runtime dependencies match, so
  that archive can retain older test requirements. Include the test definitions
  in publication comparison before relying on them in a sandbox that tests
  directly from the published channel.

## Migrate CI tools after the packages are available

- Keep Pixi as the external CI entry point and the upstream standalone
  micromamba as the first-install tool for users.
- Move CI tool dependencies to the published Devkit channel as their packages
  become available. Use Pixi for the closure-only solve and install check when
  migrating the CI tools. Preserve the checks for package names and channel
  provenance. The current check uses the mamba supplied by Pixi.
- Try the channel's `bsdcpio` or `bsdtar` on the pinned Rocky RPMs used by the
  sysroot recipe. Compare the resulting sysroot files and symlinks before
  replacing Pixi's `rpm2cpio` and `cpio` inputs.
- Keep the current CI lock during package additions. The Packages workflow
  serializes runs, including publication and channel cleanup. A queued run can
  start from the latest published generation after the previous run finishes.
  Defer changes to CI tool resolution and retention until migrating the tooling
  environment. Include the resolved build tools in the input fingerprint before
  reusing builds under the migrated setup.

## Channel metadata and retirement

- After migrating CI to the published channel's tools, extend the cleanup policy
  to keep only the current package set on prefix.dev. Before removing older
  versions, solve using only the proposed retained set. Rebuild consumers whose
  exact pins still need an older archive.
- Extend `retired-packages.json` handling to remote removal of retired package
  names. Record the source revision, channel generation and resolved build
  inputs needed to trace each publication.

## Deferred work

- Package the Lua library used by `yazi` and the jemalloc used by `yazi`, `uv`
  and `difftastic`. Preserve Lua source ordering and jemalloc's address-width,
  hugepage and Rust symbol-prefix settings.
- Add per-recipe resume support when a single build approaches the job budget.
- Build Node.js from source after CPython. Measure the test suite and schedule
  it separately if needed to fit the job budget.
- Enable warnings as errors for channel builds after the CPython migration.
  Resolve the Clang warnings from flags that reach compilation steps where they
  have no effect.
- Submit the patches in [the upstream patch list](upstream-patches.txt) and the
  Neovim generator patch.

### Stable releases and additional targets

- Run representative installed packages on a glibc 2.28 host. Keep the runtime
  check separate from the ELF symbol-version audit.
- Add channel-wide filename collision checks and stable release promotion.
- Decide the compiler and SDK strategy for `osx-arm64` and extend graph
  rendering to cover additional platforms and variants.
- Check whether the pinned Rocky RPMs need vault URLs for long-term source
  availability.
