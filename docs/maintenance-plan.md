# Maintenance plan

This document records the agreed direction for reducing rebuild cost and for
organizing CI on free hosting. It is a plan, not a description of current
behavior; each phase updates the README and the affected documents when it
lands. Numbers below come from `graph audit --json` on the current recipes.

## Goals

- Day-to-day changes rebuild and test only what they affect.
- The self-hosting guarantee is verified by a separate audit instead of by every
  pull request.
- No single CI job depends on GitHub's six-hour job limit being far away.
- No package feature is disabled merely to shrink the bootstrap closure.

## Current structure that drives the plan

- `bootstrap-order.json` is one strong component plus three leaves. 35 of its 39
  recipes are mutually reachable through build and host edges, because every
  recipe builds with `clang` and `clang` itself hosts `libcxx`, `libxml2`,
  `zlib` and `zstd`. Only `gettext`, `sysroot` and `ca-certificates` sit outside
  it.
- `packages.yml` runs `dirty`, `result` and `selfhost` as three serial jobs.
  Since phase 1 each stage runs as up to three slots of one resumable driver.
- `rustup` imports the upstream `rustup-init` binary; `python` installs a
  python-build-standalone archive through uv.

## Phases

### 0. Measure

Collect per-stage and per-recipe durations from recent `packages.yml` runs.
Decide the driver's time budget, the continuation slots and the value of
shrinking the closure from these numbers rather than from estimates.

No repository change.

#### Measurements taken on 2026-12-17

Job durations come from the last 60 `packages.yml` runs (2026-10-16 to
2026-11-04); per-recipe durations come from the logs of the 2026-10-22 `main`
run 39715905618, the last run that built every stage.

| Job (runs that executed it) | min | median | max |
| --------------------------- | --- | ------ | --- |
| Dirty                       | 63  | 78     | 114 |
| Result                      | 63  | 98     | 112 |
| Selfhost                    | 106 | 141    | 147 |
| Ordinary build (serial)     | 2   | 31     | 82  |
| Independent tests (serial)  | 1   | 3      | 3   |

The three stages run in sequence, so a change that reaches the closure costs 4.5
to 5.7 hours of wall-clock time. Every stage stays below half of the six-hour
limit; the limit is not the current problem, the serial total is.

Per recipe, one run, in minutes:

| Stage    | clang | cmake | all other 37 closure recipes   |
| -------- | ----- | ----- | ------------------------------ |
| Dirty    | 70.8  | 7.7   | 26.5                           |
| Result   | 62.2  | 7.0   | 23.8                           |
| Selfhost | 71.8  | 7.8   | 54.4 (zstd 14.7, openssl 10.8) |

Consequences for the phases below:

- `clang` is about two thirds of every stage. In `Dirty` and `Result`, which run
  no upstream tests, shrinking the closure saves roughly 20 minutes per stage.
  The `Selfhost` saving is not known yet: its other 37 recipes total 54.4
  minutes with only `zstd` and `openssl` broken out, and most of the recipes
  that phase 2 removes do run upstream tests there. Phase 2 is therefore decided
  after phase 1 has recorded per-stage durations, see "Before phase 2".
- Eight failed or cancelled runs between 2026-10-18 and 2026-10-20 spent 63 to
  114 minutes each in `Dirty` before failing. The driver's per-recipe checkpoint
  is what turns these into partial reruns.
- Parallelizing the ordinary build matters more than its median suggests: the
  82-minute case is 28 ordinary recipes built one after another, with `black`
  (32 minutes) alone accounting for 40 percent.
- The 14.7-minute `zstd` and 10.8-minute `openssl` in `Selfhost` against 0.5 and
  1.1 minutes in `Dirty` come from upstream test suites: `bootstrap.sh` sets
  `DEVKIT_RUN_TESTS=1` only for the result-rebuild stage. Only the selfhost
  numbers are valid deadline estimates for a stage that runs tests. Per-recipe
  estimates therefore need to be recorded per stage, not per recipe.

### 1. Resumable stages and parallel jobs

Dependencies: none.

The phase lands in three steps. Each is one change that can be validated on its
own; 1b is the first that touches `packages.yml`.

#### Status (2026-12-17)

All three steps are implemented; see the [package CI reference](package-ci.md)
for the resulting behavior.

- 1a also introduced `--resume`. Without a switch that keeps the state, the skip
  of done recipes cannot be tested or used locally, and 1b only needed to add
  the deadline, exit code 75 and the CI handoff.
- The driver state lives in `.build-output/stage-work/<channel>/state.json`, not
  under `output/`, so that cleaning build outputs cannot remove it.
- The estimates in `scripts/bootstrap-estimates.json` are still the placeholders
  derived from the measurements above. Replace each stage's entry after its
  first run with the durations recorded in the work artifact
  (`python3 scripts/stage-state.py estimates --work ...`).
- The ordinary jobs chain nine dependency levels; the current graph needs nine
  for a full rebuild. The plan job fails a deeper graph.
- The reusable job definition is `package-job.yml`, called by the stage slots,
  the ordinary levels, the assembly and the test matrix. The single-package
  build itself is `scripts/build-package.sh`, shared by the stage driver and the
  ordinary build. Package tests of ordinary recipes moved out of the build into
  one job per recipe against the sealed channel.
- First complete run (2026-12-17, pull request #48): every stage finished in its
  first slot. Dirty, result and selfhost took 86, 110 and 88 minutes of build
  time; the whole run took 6 hours 39 minutes, of which the three stages are 4
  hours 48 minutes and the nine ordinary levels about 1 hour 45 minutes. A slot
  continuation has therefore still never run in CI; only the pipeline tests
  cover it.
- The placeholder estimates are safe upper bounds: measured clang durations were
  55, 72 and 42 minutes against placeholders of 85, 75 and 85. Fill the entries
  in with the next change that touches the scripts anyway, because a script
  change is a global input and costs a complete rebuild.

#### 1a. Driver state

- Teach the stage driver to keep `state.json` in its work directory: `pending`,
  `done` or `failed` per recipe, produced archives with checksums, and durations
  recorded per stage. A recipe marked `done` is skipped on resume because its
  archives are already in the local channel.
- `state.json` does not record the input fingerprint of a recipe. A resume only
  ever continues the same commit inside one run, so a recipe cannot have changed
  between the interrupted job and the one that resumes it. This relies on the
  state being restored only from an artifact of the same run; a state that
  outlives its run, for example in durable storage, needs an input check before
  a `done` entry may be trusted.
- Validate this step locally with a test beside `test-bootstrap-stage.sh`; it
  does not change CI.

#### 1b. Artifacts, deadline and continuation jobs

- Add `--resume` and `--deadline`. The driver does not start a recipe when
  `now + estimate(recipe)` exceeds the deadline. Exit codes: `0` complete, `75`
  incomplete but healthy, anything else failed. The deadline stays well below
  `timeout-minutes`, because a job killed by the timeout cannot upload.
- The first estimate for a recipe is a placeholder. One run of each stage
  replaces it with the durations that `state.json` records; the placeholder only
  has to be safe enough for that first run.
- Upload the work directory as one artifact per job. Build trees are not
  carried; an interrupted recipe restarts from scratch.
- Add up to two continuation jobs per stage. Each runs only when the previous
  job reported `incomplete`, downloads the previous artifact and resumes. The
  final gate treats `incomplete` without a following slot as failure.
- A rerun of a failed job downloads its own earlier artifact from the same run
  before starting.

#### 1c. Parallel ordinary builds and tests

- This step touches only the ordinary build and test jobs, not the stage driver,
  so it can proceed in parallel with 1a and 1b.

- Fan ordinary recipes and independent package tests out with
  `strategy: matrix`. The planner groups ordinary recipes by dependency level;
  levels are chained with `needs`. Tests run one package per job.
- Extract the single-package build into a reusable workflow so the stage jobs
  and the matrix call the same definition.

### 2. Shrink the bootstrap closure with published minimal variants

Dependencies: phase 1, so that validating a changed closure is cheap, and the
measurement below.

The phase lands in two steps, each one pull request with a complete rebuild:
first `clang-minimal` and the recipes that build with it; then `cmake-minimal`
with the rewritten `bootstrap-order.json`. The first step changes the tool the
closure builds with and shrinks nothing yet: `clang` stays a member and
`libxml2` is still hosted by `libarchive`, which the full `cmake` needs. The
closure shrinks in the second step. The measured estimates from phase 1 go into
the first, since it changes the scripts anyway.

#### Status (2026-12-19)

Both steps are implemented and wait for their first complete build.

- `clang-minimal` builds from the shared `clang/build.sh` with
  `DEVKIT_LLVM_PROFILE=minimal`; `cmake-minimal` from the shared
  `cmake/build.sh` with `DEVKIT_CMAKE_PROFILE=minimal`. Every recipe builds with
  them: build scripts take the compiler from `DEVKIT_TOOLCHAIN`, the compiler
  configuration from `DEVKIT_CLANG_CFG` and `cmake` from the front of `PATH`.
- The closure is `sysroot`, `llvm-libgcc`, `libcxx`, `gnuconfig`, `make`,
  `pkgconf`, `zlib`, `ninja`, `clang-minimal`, `cmake-minimal`, `perl` and
  `libxcrypt`, twelve recipes instead of 39. `clang` and `cmake` are ordinary
  packages now.
- Two deviations from the expected list above. `perl` and `libxcrypt` stay:
  libxcrypt's `configure` runs two Perl scripts and Perl hosts libxcrypt, a
  cycle that only a generation can resolve. `zstd` leaves: it was hosted by
  `clang` for compressed debug sections, which no recipe needs from a build
  tool, so `clang-minimal` is built without it.
- The first complete build found a configure leak: the bootstrap picked up the
  host OpenSSL, and every later `try_compile` linked against its `libcrypto`,
  which needs glibc 2.34 symbols the sysroot does not have. The build now passes
  `-DCMAKE_USE_OPENSSL=OFF -DENABLE_OPENSSL=OFF`; the package's README records
  the reduction.
- The result stage then found one more toolchain assumption: zlib's coverage
  test links `-coverage`, which needs the compiler-rt profile runtime that
  `clang-minimal` does not ship. zlib now builds `infcover` without
  instrumentation for the minimal toolchain; the test still runs and only the
  llvm-cov summary is dropped.
- The stage checks cover the closure only: `check-result.sh` solves and installs
  the twelve packages and runs the compiler-policy probes against
  `clang-minimal`.
- The planner no longer lets test requirements order builds. With `clang` and
  `cmake` outside the generation, their consumers' tests would otherwise form
  cycles with them.
- The estimates are the measured durations of pull request #48 and of the
  experiment, rounded up.
- The dependency levels grow from nine to eleven: `clang` and `cmake` are
  ordinary packages now, and `curl` sits between them.

#### Before phase 2

- The first per-recipe, per-stage durations come from pull request #48
  (2026-12-17), one run. The earlier numbers in phase 0 describe older recipes
  and are not split again.
- The phase has two effects and both count. The first is how often a complete
  bootstrap runs at all: of the 68 commits since August that changed recipes
  without touching more than twelve, 20 changed only recipes that this phase
  removes: `cmake` 3, `perl` 6, `curl` 4 (one commit touched both), `libuv` 2
  and one commit each for six other recipes. Those become ordinary rebuilds.
  Thirteen changed recipes that stay in the closure and keep triggering it. The
  second effect is the time saved each time a bootstrap does run.
- For the second effect, sum the time of the removed recipes over all three
  stages, not only `Selfhost`: 20 minutes in dirty, 26 in result and 23 in
  selfhost, 68 of 285 build minutes. Selfhost alone is 23 minutes.
- `zstd` and `zlib` stay in the closure because `clang` hosts them, so their
  test time is not part of the saving.
- `clang` is 169 of the 285 build minutes. Shrinking the rest of the closure
  cannot touch that share; `clang-minimal` and the audit split in phase 5 are
  what can.
- `clang-minimal` was measured on one runner (run 50204640427, four cores): the
  unchanged `clang` recipe took 68.7 minutes and an X86-only copy without
  libxml2 took 52.6, a saving of 16 minutes or 24 percent per stage, 48 over
  three stages. That matches a local dry run of the configuration, which counts
  3626 compile steps against 4618 and 301 links against 402: the eighteen
  removed backends are lighter than average. One run only, and clang has varied
  between 42 and 72 minutes between runs, so treat the difference, not the
  totals, as the result.
- Two options do not help. `CLANG_ENABLE_STATIC_ANALYZER=OFF` changes nothing
  because Sema needs the library. `LLVM_BUILD_TOOLS=OFF` also drops `llvm-ar`,
  `llvm-nm` and the other tools the closure builds with.
- With the minimal compiler the closure saves about 40 minutes per stage against
  the current 86 to 110: 16 from `clang-minimal` and 20 to 26 from the removed
  recipes. `clang-minimal` remains the largest single package in the closure at
  53 minutes; the selfhost stage removed by phase 5 is the larger saving per
  run.
- Decide from the two effects together. If the sum of the second effect is small
  but the first stands, the phase is still worth doing; phase 3 then starts on
  the smaller closure either way.

- Add `cmake-minimal` as its own recipe directory, built with upstream
  `./bootstrap && make` and bundled third-party libraries. It needs only `make`
  and `clang`, removes the `cmake` <-> `ninja` cycle and no longer depends on
  libarchive, curl, expat, jsoncpp, libuv, rhash, cppdap, bzip2, liblzma,
  libiconv, openssl or anything below them.
- Add `clang-minimal` with `LLVM_TARGETS_TO_BUILD=X86` and
  `LLVM_ENABLE_LIBXML2=OFF`. No recipe cross-compiles, so the other backends
  serve only the published `clang`. In LLVM 23 libxml2 is used by
  `WindowsManifest`, `llvm-mt` and the COFF flavor of LLD only; on Linux it
  changes nothing a recipe uses. The note in `recipes/clang/README.md` that the
  seed's XML dependency must be kept applies to Windows targets and is corrected
  when this lands.
- Both are content packages installed under `lib/devkit/libexec/<name>/bin`, off
  the public PATH. Build scripts prepend that directory inside the build process
  only; no activation script. The binaries keep their upstream names. Their
  tests run with an explicit PATH and include a reverse check that the removed
  features are absent.
- `cmake` and `cmake-minimal` are separate recipes, not outputs of one recipe:
  the graph tool treats a recipe as one unit, and the full output would pull the
  removed dependencies back into the same node. They share sources, patches and
  `build.sh` through `path:` references and move to new versions together.
- Recipes inside the closure build with the minimal variants. The full variants
  are ordinary downstream packages.
- Rewrite `bootstrap-order.json`. Expected closure: `sysroot`, `llvm-libgcc`,
  `libcxx`, `gnuconfig`, `make`, `pkgconf`, `ninja`, `zlib`, `zstd`,
  `clang-minimal`, `cmake-minimal`, `clang`, plus `ncurses` and `gettext` if
  still required. `curl`, `openssl`, `perl`, `icu`, `krb5`, `libxml2` and the
  rest become ordinary recipes.
- Record the libexec exception in the minimal recipes' READMEs and in
  `docs/development-layout.md`; teach `check-package.py` the exception.
- Extend `check-package.py` with a `NEEDED` audit. It checks layout and RUNPATH
  today, so a recipe that forgets its reverse check can link a host library
  without the audit noticing. For every package-owned ELF, require each `NEEDED`
  entry to resolve under the prefix or the sysroot, allowing `linux-vdso` and
  the loader. The `cmake-minimal` bootstrap picked up host OpenSSL this way; its
  own test would have caught it, but the build failed before the tests ran.
- The first complete build failed on exactly this gap: `clang-minimal`'s
  binaries carried `$ORIGIN:$ORIGIN/../../../lib` but kept `libLLVM` and
  `libclang-cpp` in `$ORIGIN/../lib`, so `clang++` exited 127 in
  `check-result.sh` after the channel was sealed. `check-package.py` accepted
  the RUNPATH because both entries stay inside the prefix; it does not ask
  whether a `NEEDED` entry resolves. The build now adds `$ORIGIN/../lib`.
- Follow-ups from the first build, not applied yet: `LLVM_ENABLE_ZLIB=OFF` would
  remove `zlib` from the closure because no recipe uses compressed debug
  sections, and the 171 installed static libraries are unused by every recipe.
  Both need a build to validate. `LLVM_ENABLE_LIBCXX=ON` only duplicates the
  `-stdlib=libc++` the flags already carry and warns once per C++ compile.
- The "Historical CMake bootstrap patch" finding is resolved: the patch exists
  for `./bootstrap`, and `cmake-minimal` is the supported bootstrap path.

The closure shrinks by removing dependencies from the build tools, not by
disabling features users receive. If a variant turns out to need a permanent
feature reduction, record it in the README as a deliberate exception first.

### 3. Reproducible builds and the comparison tool

Dependencies: phase 2, so the set that must be reproducible is small.

- Add a comparison tool that hashes every file outside `info/` in two archives
  and reports equality. Build number and build string are excluded by
  construction because an identical rebuild is never published.
- Make the bootstrap closure bit-reproducible first: fixed archive timestamps,
  deterministic `-frandom-seed`, stable parallelism, fixed build paths. Then
  classify every non-leaf ordinary package as tier A (reproducible) or tier B
  (not yet) in recipe metadata, with the reason recorded beside tier B recipes.
- Comparison is strict. Normalization beyond build metadata needs a written
  reason next to the comparison rule.

### 4. Output-equality pruning

Dependencies: phase 3.

- Order per package: rebuild, test, compare, prune. A package is pruned only
  when its rebuild and tests pass and its payload matches the published archive.
  The rebuilt archive is discarded.
- Build edges do not propagate a change: a newer `pkgconf`, `make` or `ninja`
  does not select consumers on its own.
- Statically linked outputs are never pruned; a build dependency is part of
  their payload.
- The bootstrap closure is pruned like any other package. Its being one strong
  component is a property of build edges, and build edges no longer select
  consumers. A changed `libcxx` still reaches `clang`, because the rebuilt
  `clang` differs and is published; a changed `make` stops at `make`, because
  the rebuilt consumers are identical. The self-hosting proof is the audit in
  phase 5, not the pull-request path.
- Write `fingerprints.json` into the published channel: the build-input
  fingerprint of each published package. Pruning and comparison use it to locate
  the archive that corresponds to a rebuild.
- Before enabling pruning, review the `tests:` sections of every pruning point.
  An installed-package test suite is the only semantic check that runs after a
  pruned rebuild, so its coverage bounds what pruning can guarantee.

#### Reusing pull-request results after the merge

A merge triggers a second complete build, although the pull request already
built and tested the same inputs: for a change to the closure or to a global
input that is about five hours on the request and five more on `main`. Today
nothing can be reused: an artifact read with `actions/download-artifact` belongs
to one run, an `actions/cache` entry saved from a pull request cannot be read by
`main`, and ordinary outputs are sealed to one commit and plan.

The artifacts of the pull request's run are the storage. They already exist,
need no new account or quota, and keep the rule that a pull request publishes
nothing outside the repository:

- The pull request uploads `selfhost-channel` and `ordinary-channel` with a
  longer retention, and `fingerprints.json` beside them. Three days, the current
  default, is shorter than many reviews; raise it for these two.
- On a push to `main`, the plan job resolves the merged commit to its pull
  request with `gh api repos/<repo>/commits/<sha>/pulls`, which covers merge and
  squash commits, and finds the successful Packages run of the head commit with
  `gh api ".../actions/runs?head_sha=<sha>"`. It downloads the artifacts with
  `gh run download`. This needs `actions: read` and the built-in token; the
  download action cannot cross runs.
- Reuse requires three conditions: the head commit's tree equals the merge
  commit's tree, the pull request's run succeeded, and the artifacts pass the
  checks made with the code checked out on `main`. Otherwise the run falls back
  to a complete build. A missing artifact, for example after its retention, is
  the same fallback and not an error.
- Which packages are taken follows the pruning rule: a package whose fingerprint
  matches is taken, tested and published; every other package is rebuilt,
  compared and published as usual.
- Until this lands, a merge rebuilds everything. That is accepted for now: it
  costs about five hours per merge of a change to the closure or to a global
  input and needs nobody's attention. The selfhost channel alone could be reused
  earlier through its existing input-hash check; it was left with the rest so
  that there is one reuse rule.
- The published binary then comes from the pull request's run rather than from a
  build of the merge commit. Record this in the README. The tree condition is
  what makes it acceptable: the workflow and scripts that built it are the ones
  the merge contains. Relaxing it publishes binaries that no reviewed code
  built.

Rejected storages: a second prefix.dev channel per pull request. The free tier
allows public channels but they would have to be created and deleted through an
external account, and an upload from a pull request has to be confirmed to work
with trusted publishing. Artifacts need none of that. If artifact retention ever
becomes the limiting factor, revisit this with the measured numbers.

### 5. Separate bootstrap audit from the daily pipeline

Dependencies: phase 4. The pull-request path that this phase leaves behind is an
affected build with pruning; without it every closure change still selects the
complete generation.

Not moved earlier, although the selfhost stage costs 89 minutes in every run
that builds the closure: a closure built in one generation with the published
toolchain cannot cover every change. `clang` pins its build dependency to its
own version and hosts the matching `libcxx`, so a toolchain version bump, a new
member or a changed build method needs the staged path from the seed. Deciding
per package whether the published channel suffices is planner work that belongs
with the selection rules of phase 4. Dropping only the selfhost stage would save
the 89 minutes and keep the staged path, at the price of publishing the result
generation without the per-request proof that it rebuilds itself; it was left
undone to keep one bootstrap policy until the audit exists.

- Add `bootstrap.yml`: the full seed-to-selfhost build and an unpruned
  self-iteration of the closure, triggered on schedule, manually, and when the
  seed, `bootstrap-order.json` or a closure recipe's build method changes.
- Each audit writes a transcript: input channel hash, output channel hash,
  convergence result.
- `packages.yml` keeps plan, affected build with pruning, installed tests and
  publication. The three six-hour stage jobs leave the pull-request path.
- Update the README sections on bootstrap validation and rebuild policy: the
  fixed point is an audit property, not a per-change requirement.

### 6. Python from source

Dependencies: phase 1 only. It is scheduled after the phases that change the
structure of the pipeline (1 to 5), because it changes how one package is built
and nothing in the pipeline depends on it. It moves earlier only when a concrete
need to change the `python` build comes up.

- Build CPython with the channel `clang` against the channel's `openssl`,
  `zlib`, `bzip2`, `liblzma`, `libffi`, `expat`, `ncurses` and `libxcrypt`.
- Patch the upstream install rules so headers and the standard library land
  under `lib/devkit/include/python-<version>` and the private layout, instead of
  moving files after installation.
- Apply the `$ORIGIN` RUNPATH policy to `libpython`.
- Keep the current `tests:` section (runtime probe, venv, pip, uv tools).
- Decide whether to run the upstream test suite at build time or in an
  independent job, using the measured duration.

### 7. Channel cleanup after publication

Dependencies: the publish job in `packages.yml`, which exists today. Phases 3 to
6 do not change the upload step, so this phase is independent of them and is
placed last because it changes only what the channel retains, not what is built
or published.

Every push to main with `build_required == true` uploads the affected archives
unconditionally, and nothing removes the builds they supersede. On 2026-12-19
the public channel held 260 `linux-64` and 28 `noarch` variants for 105 package
names; 100 names had more than one build, up to five for `lazygit`. Solvers take
the highest build number, so the extra variants mainly consume space and clutter
the channel page, but a stale lockfile or an exact build pin can still select a
variant that no current recipe produces.

Cleanup is two stages, because prefix.dev separates reversible removal from
permanent deletion. A variant is identified by subdirectory and exact filename,
not by version.

- Yank on every publish, after the upload has succeeded. Yanking removes a
  variant from new solves and is reversible with unyank; it needs only
  Read/write access, which the upload source already has. The upload returns
  before the channel's asynchronous reindex finishes, so poll the inventory
  until every uploaded filename is visible before computing the stale set.
- Delete on a schedule. Deletion is permanent and needs Read/write/delete. A
  separate weekly workflow deletes yanked variants that were created more than
  fourteen days ago; the schema has no yank timestamp, and `createdAt` is the
  conservative bound because a variant can only be yanked after it was created.
  This keeps the immediately previous build as a rollback target while a publish
  is young. Do not use `startBatchDeletePackages`: it deletes every variant of a
  package name, including the one just published.

Rules for the keep set:

- The unit is a package name, version and subdirectory that appears in
  `channels/result`. Only names uploaded by this run are eligible; a name that
  was not rebuilt keeps every variant, because `channels/result` contains the
  whole closure only when bootstrap ran and otherwise only the changed ordinary
  packages.
- Within one (name, version, subdirectory), keep the archives this run uploaded
  and yank every other variant. This removes superseded builds and keeps older
  versions, which compatibility outputs may pin exactly. Removing old versions
  is a separate decision that needs an audit of those pins.
- Every recipe currently produces at most one variant per subdirectory, and the
  planner rebuilds whole recipes, so the uploaded filename identifies the
  current variant. If variant matrices are introduced, compute the keep set per
  variant key instead of per filename.
- Read the published set from `info/index.json` inside each uploaded archive,
  not by splitting filenames: package names contain hyphens. Write it as a
  manifest artifact in the publish job so the cleanup deletes exactly what that
  job uploaded.

Inventory and credentials:

- Enumerate the channel through GraphQL, not repodata. The query
  `package(channelName, name) { variants { page { filename platform yankedReason hidden createdAt } } }`
  returns every variant, including yanked and hidden ones. The public
  `repodata.json` does list all live variants, but it is regenerated by the
  asynchronous reindex and must drop yanked variants, so a cleanup that reads it
  cannot see what it already removed.
- Use `batchYankPackageVariants(channelName, entries, reason, alsoHide)` and
  `batchDeletePackageVariants(channelName, entries)` with
  `PackageVariantInput { subdir, filename }`. The REST fallback is
  `DELETE /api/v1/delete/:channel/:subdir/:filename`. Reindex runs automatically
  after either; do not trigger it.
- Keep OIDC trusted publishing and do not add `PREFIX_API_KEY`. The publish job
  already has `id-token: write`; exchange the GitHub OIDC token with audience
  `prefix.dev` at `POST /api/oidc/mint_token` with `{"token": ...}`, then send
  the returned bearer token in the `Authorization` header. Verify with one yank
  in a throwaway channel that the minted token is accepted by the GraphQL
  mutations: the documentation spells out API keys for REST, while rattler-build
  uses the same bearer credential for uploads. The scheduled delete workflow
  gets its own Repository Access source in Read/write/delete mode, matched on
  its workflow filename, so the publish workflow keeps Read/write and cannot
  delete.

Visibility and tests:

- Run cleanup as its own job that needs the publish job and is skipped unless
  the publish succeeded, so a cleanup failure does not mark a successful publish
  as failed. Write the kept, yanked and deleted filenames to the job summary and
  upload the manifest as an artifact.
- The existing `concurrency` group already serializes main pushes with
  `cancel-in-progress: false`; keep the cleanup in the same workflow so it
  cannot race a newer publish, and never run it when the upload failed.
- Add `--dry-run` to the script and unit tests for the keep computation beside
  the existing script tests: fake a GraphQL inventory and a manifest, and assert
  that a rebuilt name loses only its older builds, that a name which was not
  rebuilt is untouched, and that a version bump keeps the old version.

When this lands, update the README publishing paragraph and `docs/package-ci.md`
to say that publication also prunes superseded builds and that yanked variants
remain in the channel for fourteen days before the scheduled delete removes
them.

## Deferred until a trigger

- Rust from source. Keep `rustup` with the exact `rust-toolchain-lock`.
  Stage-two `rustc` needs a matching LLVM major version and four to six hours;
  revisit with a per-recipe resumable build.
- Per-recipe resumable builds (`long` recipes). Only when a single recipe
  approaches one job's budget.
- Automatic build-number bumps for affected outputs.
- Node.js from source. Its build fits the job limit; its test suite is the part
  to schedule separately. Requires phase 6 first.
- Moving the whole-closure bootstrap cache from artifacts to durable storage.
  Only if measurement shows the three-day retention causes repeated builds.

## Rejected

- Splitting recipes into per-package repositories with a submodule umbrella. One
  pull request must be able to introduce a provider and its consumers, the
  planner needs the whole working tree, and cross-cutting toolchain changes
  touch most recipes at once. A reusable workflow gives per-package build
  isolation without repository boundaries.
- Disabling features permanently in the published tools to shrink the closure.
  The minimal variants achieve the same closure without changing what users
  install.
