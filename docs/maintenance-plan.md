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
  no upstream tests, removing recipes from the closure saves roughly 20 minutes
  per stage, but `clang` itself stays the largest cost. The `Selfhost` saving is
  not known yet: its other 37 recipes total 54.4 minutes with only `zstd` and
  `openssl` broken out, and most of the recipes that phase 2 would have removed
  do run upstream tests there. Phase 2 was implemented and then abandoned; see
  its section.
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

### 2. Shrink the bootstrap closure (abandoned)

Status: abandoned on 2026-12-20. The phase was implemented and reached a
complete build in pull request #48, but the result is not publishable, and the
variant that fixes it saves nothing. The closure stays at 39 recipes with the
full `clang` and `cmake`. The implementation was discarded; this section keeps
what it measured and why nothing remains to gain.

#### What was measured

- The first per-recipe, per-stage durations come from pull request #48
  (2026-12-17), one run. The earlier numbers in phase 0 describe older recipes
  and are not split again.
- The phase had two effects. The first is how often a complete bootstrap runs at
  all: of the 68 commits since August that changed recipes without touching more
  than twelve, 20 changed only recipes that the shrink removes: `cmake` 3,
  `perl` 6, `curl` 4 (one commit touched both), `libuv` 2 and one commit each
  for six other recipes. Those become ordinary rebuilds. Thirteen changed
  recipes stay in the closure and keep triggering it. The second effect is the
  time saved each time a bootstrap does run.
- For the second effect, sum the time of the removed recipes over all three
  stages: 20 minutes in dirty, 26 in result and 23 in selfhost, 68 of 285 build
  minutes. `clang` is 169 of the 285; shrinking the rest cannot touch that
  share.
- `clang-minimal` was measured on one runner (run 50204640427, four cores): the
  unchanged `clang` recipe took 68.7 minutes and an X86-only copy without
  libxml2 took 52.6, a saving of 16 minutes or 24 percent per stage, 48 over
  three stages. One run only, and clang has varied between 42 and 72 minutes
  between runs, so treat the difference, not the totals, as the result.
- Two options do not help. `CLANG_ENABLE_STATIC_ANALYZER=OFF` changes nothing
  because Sema needs the library. `LLVM_BUILD_TOOLS=OFF` also drops `llvm-ar`,
  `llvm-nm` and the other tools the closure builds with.

#### What the implementation found

- Both steps were implemented: `clang-minimal`, `cmake-minimal`, a twelve-recipe
  closure and every recipe building with the minimal tools. The first complete
  build reached the ordinary levels.
- The removed packages are still built, once as ordinary packages instead of
  three times in the closure. The full build saves little: `clang-minimal` is
  almost as expensive as `clang`, and the ordinary build grows by the removed
  recipes and its level jobs. The bootstrap time is unchanged: what used to be
  built a second time in the closure is built as an ordinary package instead.
- The only gain is incremental, and it belongs to the leaky variant alone: a
  change to a removed recipe no longer invalidates the bootstrap cache, because
  it is outside the fingerprint. That saves the three bootstrap stages, about
  4.7 hours, for such a change.
- The removed packages are user-facing, and the minimal toolchain leaks into
  their artifacts: `curl-config --cc` and perl's `Config.pm` record
  `clang-minimal`, which users do not install. That is a user-visible bug, not a
  build detail.
- Fixing the leak needs a second pass: build the removed libraries with
  `clang-minimal` to bootstrap the full `clang` and `cmake`, then rebuild them
  with the full `clang`. That variant saves nothing. The extra pass adds about
  27 builds, and the incremental gain disappears: those libraries are inputs of
  `clang` and `cmake` in the closure again, so a change to one of them still
  rebuilds `clang` and through it most of the channel, exactly as before. The
  phase no longer pays for its complexity.

#### Decision

- Shrinking the closure and then rebuilding the user-facing libraries with the
  full `clang` saves neither build time nor rebuilds. Only the variant that
  ships the leak gains anything, and it is not publishable.
- Keep the 39-recipe closure with the full `clang` and `cmake`, built in
  generations as before phase 2. Do not publish packages built with the minimal
  tools.
- Move the rebuild-cost goal to phase 4 (output-equality pruning) and phase 5
  (separate audit). Pruning stops a change at the package whose payload is
  identical, and the audit takes the full closure off the daily path; neither
  needs a smaller closure.
- The NEEDED audit from the phase 2 findings is implemented: `check-package.py`
  requires each `NEEDED` entry to resolve through the ELF's RUNPATH or a sysroot
  library directory, allowing the virtual DSOs, the loader and the host glibc.
  The clang-minimal RUNPATH failure would have been caught at package time, and
  the audit found the same class of bug in `keyutils`: its sbin tools carried a
  bin-relative RUNPATH and could not find `libkeyutils.so.1`.

### 3. Reproducible builds and the comparison tool

Status (2026-12-22): 3a is implemented; 3b is not. The set that must be
reproducible is the 39-recipe closure plus the non-leaf ordinary packages; phase
2 no longer shrinks it.

#### 3a. Comparison tool

Dependencies: none.

`scripts/compare-archives.py` takes two package archives (`.conda` or
`.tar.bz2`), hashes every payload member outside `info/` and reports equality.
Build number and build string live in `info/`, so an identical rebuild compares
equal without normalization. Symlink and hardlink targets are compared;
directory entries are ignored. `--json` prints the report; the exit status is 0
when equal and 1 when different. The comparison is strict: normalization beyond
build metadata needs a written reason next to the comparison rule. Five unit
tests cover equal archives, changed content, a missing file, ignored `info/` and
symlink targets.

#### 3b. Reproducible closure

Status (2026-12-22): builds run in a fixed path inside a mount namespace, the
archive normalization is implemented, and zlib and ninja are bit-reproducible
with ThinLTO. The tier classification is open.

Local experiments against the CI selfhost channel (building zlib and ninja twice
with different output directories) found the following sources of variation:

- **Fixed build path.** `build-package.sh` now runs every build through
  `scripts/build-in-namespace.sh` in a user + mount namespace. A per-build work
  directory is bind-mounted at `/tmp/devkit-build/out`, the real output
  directory's source cache is bind-mounted inside it, and rattler-build gets
  `--no-build-id`, so the build directory is
  `/tmp/devkit-build/out/bld/rattler-build_<recipe>` for every build. The
  compiler therefore sees the same `SOURCE_FILENAME` and the same build prefix,
  and ThinLTO module hashes do not depend on the real output directory. A
  per-build work directory backs the bind mount, so concurrent builds of the
  same recipe do not collide. The source cache is bind-mounted from the real
  output directory and stays shared; rattler-build's source cache uses file
  locks. The archives are copied back to the real output directory. The workflow
  enables unprivileged user namespaces on Ubuntu 24.04 with
  `sysctl -w kernel.apparmor_restrict_unprivileged_userns=0`. The namespace maps
  the calling user to itself and drops the mount capabilities before the build
  runs. Mapping to root instead broke GNU make's build-tree test suite: its
  non-writable `TMPDIR` test succeeds as root because root bypasses the
  permission check. The single-uid mapping also makes `setuid`/`chown` to uid 0
  fail with `EINVAL` instead of `EPERM`; libuv's test suite is patched to accept
  that, with a TODO to upstream the fix.

- **Text prefixes.** Rattler-build records the host prefix in `paths.json` and
  in text files such as `.pc`. With the fixed build path that prefix is already
  the same 255-byte value for every build, and it is a valid install-time
  placeholder: the installer replaces it with the install prefix. This was
  verified by installing an unnormalized archive into a test prefix, where
  `zlib.pc` showed that prefix. No post-build path rewriting is needed.
  `binary_relocation: false` only disables rattler-build's RUNPATH relinking; it
  does not disable this prefix substitution. The historical
  `/opt/anaconda1anaconda2anaconda3` convention is not needed either: the
  placeholder only has to be unique and absolute, and the fixed build path
  already provides that.

- **Info metadata.** `info/index.json` records the build time, and
  `info/recipe/rendered_recipe.yaml` records the build timestamp. These fields
  are informational, but they still make two otherwise equal archives differ.
  `scripts/normalize-timestamps.py` rewrites them to the fixed epoch after every
  build. The rendered build directory is already fixed by the mount namespace
  and is left unchanged. Provenance remains in the build number and the
  channel's upload records, not in the package timestamp: the repodata timestamp
  is read from `info/index.json` and therefore also becomes the fixed epoch.
- **ELF symbol tables (ThinLTO).** Ninja's CMake enables interprocedural
  optimization, and CMake's Clang support selects ThinLTO. ThinLTO promotes
  internal-linkage symbols that are referenced from another module and renames
  them with a `.llvm.<module hash>` suffix. That hash is the SHA-1 of the module
  bitcode, and the bitcode contains `SOURCE_FILENAME`, the input path passed to
  `clang -c` (CMake passes absolute paths). The symbol names therefore depend on
  the build directory, even though the payload does not.

  Flags that were checked and do **not** help: `-frandom-seed` is a GCC option
  and Clang ignores it; `-fno-unique-internal-linkage-names` controls the
  unrelated `.__uniq.<hash>` suffix on internal functions and is off by default;
  `-ffile-prefix-map`, `-fdebug-prefix-map`, `-fdebug-compilation-dir`,
  `-funique-source-file-names`, `-funique-source-file-identifier` and
  `-fmodule-name` do not change `SOURCE_FILENAME`. Only passing a relative input
  path does; CMake's Ninja generator uses absolute paths for out-of-source
  builds. The fixed build path is the alternative used here: it keeps the
  absolute path but makes it the same for every build.

  Two builds of ninja with ThinLTO (CMake's default) in different output
  directories produce the same SHA-256 for the whole archive; the 91
  `.llvm.<hash>` local symbols are identical. The earlier full-LTO patch is
  removed because it is no longer needed. Other packages should still be checked
  for `.llvm.<hash>` local symbols when they are classified: the fixed path
  removes the build-directory dependence, but a package that embeds the build
  path in another way may still need a recipe fix or a documented comparison
  normalization.

Timestamps: ZIP entries use 1980-01-01, the ZIP epoch floor and the convention
used by conda-build (verified on a conda-forge package: the `pkg-*.tar.zst` and
`info-*.tar.zst` entries are 1980-01-01). The same fixed epoch is applied to tar
members. Rattler-build sets every member's mtime and the `info/index.json`
timestamp to the current build time and exports `SOURCE_DATE_EPOCH` to the build
script from that value; it does not read `SOURCE_DATE_EPOCH` as an input, so
setting it outside `rattler-build` does not change the package timestamp.
`scripts/normalize-timestamps.py` therefore rewrites the archive after the
build. Build tools can still honor `SOURCE_DATE_EPOCH` themselves, for example
clang uses it for `__DATE__` and `__TIME__`. Because rattler-build exports the
current build time there, payload-embedded build dates are still not
deterministic in general; they are a remaining risk to check when packages are
classified, and they would need a fixed `SOURCE_DATE_EPOCH` exported by the
build script or a rattler-build change. Perl is the one known case: its
`Configure` overwrites `-Dcf_time` and `-Dmyuname`, and `perl.c` compiles
`__DATE__` and `__TIME__` into `PERL_BUILD_DATE`. The recipe now uses the
`config.over` hook that Debian and Fedora use for the configure-time metadata
and appends `PERL_BUILD_DATE` to `config.h` as Debian and OpenEmbedded do.

The fixed epoch is a deliberate simplification: package mtimes do not carry
provenance, and a single value keeps the archive independent of the build time.
Debian and Fedora instead use `SOURCE_DATE_EPOCH` (the source commit timestamp).
If provenance is needed later, use `SOURCE_DATE_EPOCH` for tar and clamp ZIP
entries to at least 1980-01-01. That is the Debian and Fedora scheme; it needs
the source commit timestamp passed into the build, which the current scripts do
not do.

Build IDs: the current link flags do not request one, so there is nothing to
normalize. If build IDs are added, use `-Wl,--build-id=sha1` (the Fedora
default) rather than `--no-build-id`; the ID is a hash of the linked output, so
it becomes reproducible once the output is path-independent.

Remaining for 3b:

- Make the bootstrap closure bit-reproducible first. Timestamps are covered, the
  fixed build path makes the prefix identical, ninja's ThinLTO is fixed, and the
  audit in 3d found only `openssl` and `ncurses` differing inside the closure;
  both are fixed there.
- The tier classification of packages as reproducible or not is dropped. Phase 4
  verifies the channel as a fixed point of rebuilding on every merge and keeps
  no waiver for a package that is not reproducible; such a package is a failure
  to fix, not a tier to record.

#### 3c. Manual published-channel rebuild audit

Status (2026-12-23): implemented in
`.github/workflows/reproducibility-audit.yml`.

The comparison in 3b checks two builds of the same recipe against the same
channel. It does not answer whether a published package can be rebuilt from the
published channel, which is the self-hosting property the audit needs. The same
run produces the data for the tier classification that 3b still owes.

- The workflow is triggered only by `workflow_dispatch`. The inputs select the
  channel (default `https://prefix.dev/black-desk`) and may restrict the recipe
  set. `scripts/reproducibility/audit-matrix.py` writes one matrix entry per
  recipe.
- One matrix job per recipe, `fail-fast: false`. Each job runs
  `scripts/reproducibility/repro-audit.py`, which calls
  `scripts/build-package.sh` with the published channel as the only channel.
  Closure recipes build with `variants/result.yaml`; noarch closure packages and
  ordinary recipes build without a variant config, matching `bootstrap.sh` and
  the ordinary stage.
- `scripts/reproducibility/fetch-published.py` reads the rebuilt archive's
  `info/index.json`, fetches the channel's repodata and downloads the newest
  published build with the same name and version. The job compares the two
  archives with `scripts/compare-archives.py`.
- A mismatch, a build failure or a missing published archive is recorded as a
  result, not a job failure. The matrix finishes the whole repository and
  `scripts/reproducibility/repro-report.py` aggregates the results into
  `summary.json` and `report.md`.
- Each job uploads `repro-result-<recipe>` and `repro-rebuild-<recipe>`; the
  report job uploads the report as `reproducibility-report` and writes it to the
  job summary.
- The workflow does not publish and does not change the channel. Package tests
  stay with the pull-request pipeline; the audit checks payload equality, not
  whether the package works.
- The planner excludes `scripts/reproducibility/` from global inputs, like
  `scripts/dependency-graph/`: the audit rebuilds and compares through the
  existing build scripts and does not produce package payloads. Its unit tests
  run in the Checks workflow.

The audit is manual and compares against the newest published build. Run it
after a publish that contains the current build method; an audit before that
publish reports the older build method as a difference.

Phase 4 makes the audit the same check that a pull request runs, at the scope of
every recipe: the comparison with the published archive includes `depends`, each
result carries a host profile, and one job validates the fingerprint table
against the channel (step 5 of phase 4). Until then the workflow stays as it is.

#### 3d. Audit findings

Status (2026-12-25): audit run `51745315859` on main `a6e55c43c23b` rebuilt all
98 recipes against the published channel: 97 equal, 1 different (`uv`, see
below). The previous audit (run `51408317134`, 2026-12-24, main `9f1ad07f65c7`)
found 16 different; their fixes are confirmed by the published builds. Each fix
below was checked by building the recipe twice against the published channel and
comparing the payloads with `scripts/compare-archives.py`; the next audit after
a publish that contains the remaining fix is the final check.

| Cause                                                  | Recipes                                                                                             | Fix                                               |
| ------------------------------------------------------ | --------------------------------------------------------------------------------------------------- | ------------------------------------------------- |
| Lua table iteration order in nvim's generators         | `neovim`                                                                                            | generator patch and `COMPILE_LUA=OFF`             |
| vergen build date                                      | `tinymist`, `typstyle`                                                                              | `SOURCE_DATE_EPOCH` pinned                        |
| OpenSSL "built on" date                                | `openssl`                                                                                           | `SOURCE_DATE_EPOCH` pinned                        |
| `ar` member timestamps                                 | `ncurses`                                                                                           | `ARFLAGS=-curv`                                   |
| MakeMaker install date in `perllocal.pod`              | `lei`                                                                                               | file removed                                      |
| `.pyc` and `uv_cache.json` written while packaging     | `aerc`, `b4`, `black`, `cmake-format`, `cmake-language-server`, `glib`, `lieer`, `pynvim`, `python` | `normalize-python-install.py`                     |
| Lua source order in the vendored `lua-src` crate       | `yazi`                                                                                              | `lua-src` patched to sort its sources             |
| jemalloc `configure` results taken from the build host | `yazi`, `uv`, `difftastic`                                                                          | `JEMALLOC_SYS_WITH_LG_VADDR=48`, `LG_HUGEPAGE=21` |

**Build dates.** rattler-build exports `SOURCE_DATE_EPOCH` with the current
build time, so a tool that honors it still records when the package was built.
Recipes that embed `SOURCE_DATE_EPOCH` should set a fixed value before running
the tool that reads it. The recipes in the table use 315532800 (1980-01-01), the
epoch `normalize-timestamps.py` uses. Man page generators can use the date of
the pinned release archive. scdoc needs a fixed epoch even when Make receives a
fixed release date for the binary. Generators that format the epoch in local
time also need a fixed time zone.

**neovim.** `.text` of `bin/nvim` was identical between builds; the `.rodata`
string order and the pointer tables in `.data.rel.ro` differed. Three generated
files changed from build to build: `options_map.generated.h` (hashy keeps the
caller's `vim.tbl_keys()` order within each bucket), `api_metadata.generated.h`
(libmpack writes map keys in `pairs()` order) and `vim_module.generated.h` (the
constants of `string.dump()` bytecode follow the hash order). LuaJIT randomizes
its string hash seed per process. Upstream's documented workaround is
`LUA_GEN_PRG` pointing at a LuaJIT built with `LUAJIT_SECURITY_PRNG=0`
(`runtime/doc/dev_tools.txt`). It was tried and ruled out: the metadata and the
bytecode became stable, but `options_map.generated.h` still differed between two
builds. This LuaJIT hashes table keys by string ID (the interning order) rather
than by content, so `pairs()` order follows the interning history of the
process, which differs between build environments. The recipe therefore patches
the generators: hashy sorts its input, and the generator preload encodes msgpack
maps with sorted keys under the same array-or-map rule as libmpack. The bytecode
is avoided with `-DCOMPILE_LUA=OFF`, an upstream option that embeds the Lua
source instead; `bin/nvim` grows by about 150 KB and the modules are compiled at
startup. The patches are meant to go upstream.

**ncurses.** `CF_AR_FLAGS` probes `-curvU` first, and `U` keeps the real member
timestamps. A preset `ARFLAGS=-curv` names one of the probed choices, so
configure keeps it, and `llvm-ar` writes zero timestamps without `U`. The member
order is the command-line order and was already stable.

**lei.** `ExtUtils::MakeMaker` appends the install time to `perllocal.pod` for
every module it installs. The file only documents local installs; Debian's Perl
policy drops it as well.

**Python bytecode.** The `.pyc` files did not come from the installers:
rattler-build compiles every new `.py` file that has no `.pyc` while packaging,
running `py_compile` on a temporary copy of the prefix, so the bytecode recorded
the temporary path as `co_filename` and, with timestamp invalidation, the
current time as the source mtime. uv also wrote the install time into
`uv_cache.json`, whose hash in RECORD changed with it.
`normalize-python-install`, called at the end of the nine recipes, compiles the
recipe's own sources in place with checked hash invalidation before packaging,
so rattler-build finds every `.pyc` and compiles nothing, and pins the
`uv_cache.json` timestamps. Each of the nine recipes was built twice against the
published channel and compared equal. Checked hash invalidation is the mode
CPython selects when `SOURCE_DATE_EPOCH` is set; it keeps the files valid under
whatever mtimes the installer writes.

**yazi.** The differences were layout only, and the input was not the same on
every host after all: `mlua-sys` builds Lua from the vendored `lua-src` crate,
whose build script enumerates the C sources with `read_dir`. The order is the
filesystem's directory order, which every GitHub runner type returned
differently; it became the member order of `liblua5.5.a`, which rustc bundles
into the `mlua-sys` rlib, and the layout of the binary followed it. An
experiment that built the same recipe three times in one job with the archive
members in natural, sorted and reversed order gave three different binaries on
both runner types, and the natural orders of the two types reproduce the two
layouts seen on the channel. Fingerprinting every link input confirmed it: three
runs on one runner type had identical inputs, and a local build differed in
exactly the Lua archive and its rlib. Ruled out along the way: the cargo job
count, the CPU count, ASLR, the linker thread count and call-graph section
sorting. Sorting the members at the archiver level does not help, because `cc`
assembles long archives in several host-dependent `ar` calls and sorting within
each call leaves the global order host-dependent. The recipe now overrides
`lua-src` with a patched copy that sorts the sources before handing them to
`cc`; the only `Cargo.lock` change is the one cargo itself records for an
override, the `lua-src` entry losing its crates.io source and checksum, applied
as a patch because `--locked` rejects a lockfile it has to edit.

A second build-host dependency remained: `tikv-jemalloc-sys` runs jemalloc's
`configure` on the build host, which derives `LG_VADDR` from cpuid and
`LG_HUGEPAGE` from `/proc/meminfo`. The page size is not a host property here:
yazi's `.cargo/config.toml` fixes `LG_PAGE` at 16 so that the allocator also
works on 16 KiB and 64 KiB page kernels. A runner whose cpuid reports 57 bits
built a different binary: jemalloc lays its radix tree out for the address
width, so its code, `.bss` and TLS layout changed. The recipe pins `LG_VADDR` to
48 and `LG_HUGEPAGE` to 21, the values a host without 5-level paging detects. 48
is not a compromise. `LG_VADDR` is the number of address bits jemalloc's radix
tree keeps when it stores metadata in the high bits of a pointer, and Linux
keeps ordinary mappings below 47 bits even with 5-level paging, returning higher
addresses only to `mmap` calls that ask for them, which nothing in yazi does.
Debian pins the same hugepage size and leaves `LG_VADDR` to its 48-bit build
hosts. Two local builds without the pins compare equal, and a build with the
pins equals them on a 48-bit host, so the pins change nothing but the host
dependency. The audit after the publish rebuilt yazi equal to the published
build.

`uv` and `difftastic` vendor the same allocator through the same crate. The
audit after the publish rebuilt every recipe against the channel and found all
equal except `uv`: its rebuild carried the 57-bit layout, a 2^15-entry radix
tree root in `.bss` against 2^18 in the published 48-bit build, while
`difftastic` matched only because both of its builds happened to run on 48-bit
hosts. Both recipes pin the same two values. The page size is detected there, 12
on every x86_64 Linux host, and is left alone. The audit of the fix, run twice
on its branch, rebuilds both equal to the published builds.

TODO: both libraries are vendored copies built inside consumer recipes: Lua by
`yazi`, jemalloc by `yazi`, `uv` and `difftastic`, which is why the same pins
now live in three recipes. Build each as its own package and make the consumers
link against it, so the pins live with the library. Both crates can already link
a system library. mlua uses one through `LUA_INC`, `LUA_LIB` and `LUA_LIB_NAME`
when the `lua-src` feature is off. `tikv-jemalloc-sys` 0.6 links one set with
`JEMALLOC_OVERRIDE=/path/libjemalloc.a` (or `.so`): its build script then only
emits the link flags and returns before `configure`, so the `LG_VADDR` and
`LG_HUGEPAGE` pins move into the jemalloc recipe with it. Two things do not
carry over. The bindings call `_rjem_`-prefixed symbols unless the consumer
enables `unprefixed_malloc_on_supported_platforms`, so the channel's jemalloc
has to be built with `--with-jemalloc-prefix=_rjem_` (Debian's
`rust-tikv-jemalloc-sys` instead patches `build.rs` to return before the
`prefixed` cfg is emitted and links Debian's unprefixed `libjemalloc`). And
`JEMALLOC_SYS_WITH_MALLOC_CONF` is ignored on that path, so yazi's `narenas:1`
has to be configured elsewhere.

### 4. Output-equality pruning

Status: the ordinary pipeline implements fingerprint reuse and manifest
publication. The manual audit verifies the manifest and published outputs. The
first full-scope audit after publication and the independent second build in the
PR design below are pending.

The channel is a fixed point of rebuilding: every published package rebuilds to
the same payload and `depends` from the published channel. Phase 3 verified that
once by audit. This phase makes every merge preserve the property and removes
the rebuilds that cannot change anything.

#### The check a pull request runs

For the set A of packages whose identity (version, build number) changes:

- Build each package of A twice and require equal payloads. The second build
  runs in another job, which GitHub places on another machine of the same runner
  pool. A host property that the pool does not vary is therefore not found here;
  that is accepted as the limit of sampling, not of the design. Each result
  records a host profile (CPU model, cpuid address width, hugepage size, kernel)
  so that an equality is known to be across profiles when it is.
- Require the payload or the `depends` of each package of A to differ from the
  published one. A build number is the claim that the output changed; a bump
  without a change fails. A version change starts at build number 0 and is not
  compared: there is no published archive of that version, and a package whose
  payload does not embed its version may legitimately stay the same.

In the updated channel, every package b with a package of A in its build
environment must rebuild unchanged, and every package b with a package of A in
its test environment must pass its tests again:

- BuildEnv(b) is the transitive closure of b's build and host requirements,
  including the run requirements of everything in it: what is installed into the
  prefixes the build sees. A pure run requirement of b is not part of it,
  because it cannot change b's output.
- TestEnv(b) is b's run and test requirements with their closures: what
  `rattler-build test` installs. A dependency whose SONAME moved is found here
  even when nothing was rebuilt.
- A package that had to be rebuilt but was not bumped is placed into the channel
  of the run provisionally, so that the verification of its consumers continues.
  The level finishes its recipes and then fails with the complete list; the
  author bumps those packages and pushes again. The second run takes everything
  whose inputs did not change from the cache.

The closure is one strongly connected component through build edges, so a change
to one member makes every member a b. The three bootstrap stages are the
iteration over that component and the selfhost stage is its convergence check. A
member that changed without a bump is reported like any other b, with the same
two-round workflow.

#### The fingerprint

F(P) = H(rendered recipe with number and string, recipe files, sources, variant,
global build inputs, {(kind, name, version, payload_hash(D)) for D in
BuildEnv(P)}). payload_hash is the digest `compare-archives.py` computes over
the payload members.

- Dependencies enter by their payload, not by their inputs. A dependency whose
  recipe changed but whose files did not leaves every consumer's fingerprint
  unchanged; a dependency whose files changed changes it. A hash over inputs
  would rebuild the consumers in the first case for nothing.
- The build number is part of the fingerprint because it is part of the archive:
  a cached archive with another number cannot be published as this one. It does
  not propagate through dependencies, which enter by payload.
- External packages, which only the seed stage resolves, enter by archive
  sha256.

An archive whose fingerprint equals the planned one is taken instead of
building, whether it is the published archive, an artifact of an earlier run of
this branch, or the artifact of the merged pull request, whose adoption is the
coarse form of the rule and needs no fingerprints. The decision is taken when a
level starts, because a dependency rebuilt in the same run has no published
fingerprint yet.

#### Where the fingerprints live

The fingerprint and payload hash of every published archive are written to a
noarch package `devkit-manifest`, version `0.<run id>`, whose payload is
`fingerprints.json`, keyed by archive file name. rattler-index drops unknown
fields of `index.json`, so repodata cannot carry them. The build driver computes
both values when an archive is produced and writes a sidecar beside the archive;
the sidecars travel with the channel artifacts, so a later level looks its
dependencies up in them and they are the cache index of the next run. The Plan
job fetches the table and the ordinary channel of the latest earlier run of the
branch as one artifact for the levels. Publish merges the previous table with
the run's sidecars and the uploaded set and uploads the result; the cleanup
keeps only its newest version. Plan initializes a missing table from the
published archives before any build starts. It records published contents and
uses them for dependency payload hashes. The staged bootstrap records its
archives without a build fingerprint. Ordinary builds record the inputs used to
produce their archives.

#### Build numbers, pins and helpers

Build numbers stay in the recipes and are committed. A script raises the numbers
that the plan or the previous run reports. The planner no longer requires a
larger number for a selected output; it requires a version change to start at 0
and a number never to decrease, and publish checks that the channel holds no
build of the same version with a larger number.

Build dependencies are pinned by minor version (`clang 23.1.*`) so that a
dependency update reaches its consumers without editing them; policy pins such
as the sysroot stay exact.

The helpers under `scripts/packaging` become packages. `devkit-check-package` is
written in Perl, which the seed already provides, so that the closure's tests
can run it without Python: the `python` package is a python-build- standalone
binary today and Python from source (phase 6) will itself need helpers.
`devkit-finalize-elf` is a C program instead, because patchelf rewrites files in
place and an interpreter living in the same prefix as the files it rewrites
rewrites its own loaded modules; the Perl version crashed that way during the
perl recipe's build. The Python bytecode normalizer ships inside the `python`
package: a package of its own would have to declare an interpreter, which closes
a cycle in the planner's graph. `devkit-check-package` is a test requirement, so
a change to the policy re-tests the published packages instead of rebuilding
them. The two helpers lead the bootstrap order. `patchelf`, which `finalize-elf`
ran from the CI environment without any recipe declaring it, is built from
source as a closure recipe before the finalizer: the result and selfhost stages
resolve dependencies from the closure alone, so a closure recipe's dependency
cannot stay in the seed. Orchestration scripts and the workflow are no longer
build inputs; only the build driver is, until it becomes a package.

#### Steps

1. Adopt the channels of the pull request run on a merge when the pushed tree
   equals the head of the pull request and its run succeeded; see
   `docs/package-ci.md`.
2. Helper packages, `patchelf` from source as a closure recipe, range pins;
   orchestration excluded from the planner's global inputs.
3. Identity-driven verification: the planner's classification, level boundary
   failures, `depends` in the comparison, test environment re-tests, the bump
   script.
4. Fingerprints and manifest: sidecars, the earlier run's archives as the cache,
   the skip at level start, the upload plan that leaves an equal published build
   alone and refuses a different one, manifest publication and its cleanup
   exception. The bootstrap cache key stays the raw-file hash of the driver and
   the closure's recipes; the stages rebuild the closure as one generation, and
   taking single members is deferred until a closure change is frequent enough
   to measure.
5. Audit: compare the installation payload and run dependencies at full scope,
   and check the published manifest.

### 5. Bootstrap the closure from the published channel

Status: planned. Phase 4 keeps the staged bootstrap while the fingerprint
manifest is published and the full-scope audit is run.

Dependencies: phase 4, including the full-scope audit of step 5: the published
channel must be a verified fixed point before it becomes the bootstrap input.

The seed and the three fixed stages leave the pipeline. The published channel
names no package outside itself in its run-time closure (checked against the
repodata), so the closure can be rebuilt against it. The closure is one strongly
connected component through build and host edges; the three bootstrap stages
were the iteration over that component and the selfhost stage its convergence
check. The same iteration now runs in the pull-request path with the ordinary
pruning:

- A closure job runs three rounds in `bootstrap-order.json` order. Each round
  renders every closure recipe against the working channel, including earlier
  outputs within that round, takes an archive whose fingerprint matches and
  builds the rest.
- Round three must reproduce round two's archive identities, payloads and run
  dependencies. Differences fail the job and list the affected archives. The
  final archives are compared with the published channel to select what to
  publish. The work artifact preserves the round and per-recipe progress for the
  next slot or a rerun.
- An update may adjust the order so that a changed toolchain is built before
  consumers whose builds were bumped because of it. The published dependencies
  used to start that build must satisfy its recipe.
- An unbumped package whose payload changed is reported like an ordinary one:
  the level finishes, lists it, and the author bumps it; the next run takes the
  converged archives from the cache.
- `packages.yml` keeps plan, the closure iteration, smoke, the affected build
  with pruning, the installed tests and publication. The seed fetch and checks,
  `bootstrap-stage.yml`, the stage driver, the per-stage estimates and the
  whole-closure cache key are removed; the fingerprint table replaces them.
- `smoke` runs against the converged closure channel; the seed runtime aliases
  and the bootstrap cache step go away. Adoption takes the closure channel in
  place of the selfhost channel.
- `tzdata` gets a recipe, so the published channel no longer carries a seed
  archive.
- Build dependencies are relaxed only when a toolchain bump needs the previous
  version; there is no blanket range policy.
- The audit stays a manual single-round workflow: rebuild every recipe against
  the published channel and compare. A failed audit does nothing.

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

Status (2026-12-21): implemented as immediate deletion after a publish. The
channel does not keep superseded builds: a cleanup job deletes every other
variant with the same name, version and platform as soon as the upload has
succeeded. The README records that lockfiles and exact build pins which
reference a superseded build are not supported.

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

The cleanup deletes immediately rather than yanking and deleting on a schedule.
Yanking would keep superseded files downloadable for users with lockfiles and
would keep an unyank rollback; it would also need a scheduled workflow and a
separate Read/write/delete source. This channel is a toolchain snapshot, not a
long-term archive: the project accepts that a superseded build disappears at
once, that a lockfile pinning it must be re-resolved, and that a broken publish
is rolled back by rebuilding the previous commit rather than by unyanking. A
prefix.dev channel notice can repeat the policy on the channel page.

Rules for the keep set:

- The unit is a package name, version and subdirectory that appears in the
  publish manifest. Only names uploaded by this run are eligible; a name that
  was not rebuilt keeps every variant, because the publish channel contains the
  whole closure only when bootstrap ran and otherwise only the changed ordinary
  packages.
- Within one (name, version, subdirectory), keep the archives this run uploaded
  and delete every other variant. This removes superseded builds and keeps older
  versions, which compatibility outputs may pin exactly. Removing old versions
  is a separate decision that needs an audit of those pins.
- `devkit-manifest`, the fingerprint table of phase 4, is the one exception once
  it exists: only its newest version is kept, whatever this run uploaded.
- prefix.dev regenerates a channel's repodata asynchronously after uploads and
  deletes. On 2026-12-26 the index still advertised the deleted builds and
  omitted the uploaded ones 25 minutes after a publish and a cleanup had both
  succeeded (the new archives answered 200 and the old ones 404), so every solve
  against the channel failed in that window; the index was regenerated 26
  minutes after the cleanup. The publish therefore leaves out what is already
  published with the same payload, uploads only what the storage lacks and
  succeeds only once the index lists every uploaded archive
  (`scripts/channel-index.py`); a timeout fails the job, and a rerun continues
  from the artifacts without building or uploading. Cleanup then deletes the
  superseded builds, and the window in which the index still lists them is
  harmless: the solver takes the newest build, which is already listed. Delaying
  the cleanup instead would let a concurrent build resolve and use the
  superseded builds silently.
- Every recipe currently produces at most one variant per subdirectory, and the
  planner rebuilds whole recipes, so the uploaded filename identifies the
  current variant. If variant matrices are introduced, compute the keep set per
  variant key instead of per filename.
- `scripts/published-manifest.py` reads the indexed repodata of
  `channels/result` and writes `.build-output/published-manifest.json`, which
  the publish job uploads as an artifact. Package names come from the archive
  index, never from splitting filenames. The manifest is empty when there is
  nothing to upload, so the cleanup job has nothing to delete.

Inventory and credentials:

- Enumerate the channel through GraphQL, not repodata.
  `package(channelName, name) { variants(limit, page) { page { filename platform version yankedReason hidden createdAt } } }`
  returns every variant, including yanked and hidden ones, and paginates with
  `limit` and `page`. The public `repodata.json` drops yanked variants, so a
  cleanup that reads it cannot see what it already removed.
- Use `batchDeletePackageVariants(channelName, entries)` with
  `PackageVariantInput { subdir, filename }`; it returns `Boolean!`. Batches of
  one hundred entries keep the mutation size bounded. Reindex runs automatically
  after a delete; do not trigger it.
- Keep OIDC trusted publishing and do not add `PREFIX_API_KEY`. The cleanup job
  has `id-token: write`; `scripts/channel-cleanup.py` exchanges the GitHub OIDC
  token with audience `prefix.dev` at `POST /api/oidc/mint_token` with
  `{"token": ...}` and sends the returned bearer token in the `Authorization`
  header. The publish workflow's Repository Access source must be in
  Read/write/delete mode, because the cleanup job runs in that workflow. The
  first publish after this lands verifies that the minted token is accepted by
  the delete mutation; the documentation spells out API keys for REST, while
  rattler-build uses the same bearer credential for uploads.

Visibility and tests:

- The cleanup job writes the kept and deleted filenames to the job summary and
  prints the plan as JSON; `--dry-run` prints without mutating. It is a separate
  job that needs the publish job, is skipped unless the publish succeeded, and
  sets `continue-on-error` so a cleanup failure stays visible without turning a
  successful publish into a failed run. The keep set comes from the upload
  manifest, so the cleanup does not wait for the asynchronous reindex to make
  the new variant visible.
- `scripts/tests/test_channel_cleanup.py` covers the keep computation: a rebuilt
  name loses only its older builds, a name that was not rebuilt is untouched, a
  version bump keeps the old version, already-yanked variants are left alone,
  and the platform is part of the key.
- The existing `concurrency` group already serializes main pushes with
  `cancel-in-progress: false`; the cleanup stays in the same workflow so it
  cannot race a newer publish, and never runs when the upload failed.

The README publishing paragraph and `docs/package-ci.md` record that publication
deletes superseded builds immediately and that lockfiles or exact build pins on
a superseded build are not supported.

## Deferred until a trigger

- Rust from source. Keep `rustup` with the exact `rust-toolchain-lock`.
  Stage-two `rustc` needs a matching LLVM major version and four to six hours;
  revisit with a per-recipe resumable build.
- Per-recipe resumable builds (`long` recipes). Only when a single recipe
  approaches one job's budget.
- Taking single members of the bootstrap closure by fingerprint. The result and
  selfhost stages resolve from the closure alone and rebuild every member; a
  member whose inputs match the input channel's archive could be taken instead.
  Only when a closure change is frequent enough to measure.
- Per-package reuse inside the bootstrap closure. The bootstrap cache has one
  key for the whole generation, so a changed closure member reruns the three
  stages even when every other member would hit. Only when closure changes are
  frequent enough to measure.
- Splitting `python` into an interpreter package and a standard-library package.
  The split lets the bytecode normalizer declare the interpreter as a run
  dependency instead of shipping inside `python`, and a from-source build
  (phase 6) needs an existing Python as a build dependency anyway, so the
  planner then has to accept a recipe that depends on the published build of its
  own package. Decide both with phase 6.
- Bootstrapping from the published channel instead of the seed. The published
  run-time closure already names no package outside the channel; the seed only
  starts the first generation. Dropping it means a broken channel cannot be
  rebuilt from nothing, which Debian also accepts. Decide with phase 5.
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
  Phase 2 tried separate minimal variants instead and was abandoned: the
  variants leak their toolchain into user-facing packages, and rebuilding those
  with the full tools saves neither build time nor rebuilds. The full tools keep
  their features.
- Requiring a larger build number for every selected output. It made a workflow
  edit bump every recipe; the number is now the author's claim that an output
  changed and CI verifies the claim.
- Computing build numbers at build time from the channel. The recipes would
  carry meaningless numbers and the plan would depend on channel state.
- Fingerprints over the inputs of dependencies (a Merkle hash). It rebuilds a
  consumer whenever a dependency's recipe changes, even when its files did not;
  dependencies enter by payload hash instead.
- Fingerprint fields in `index.json`. rattler-index 0.31 drops unknown fields,
  so they never reach repodata; the manifest package carries them.
- A RUNPATH finalizer written as a script, in Python or Perl. patchelf rewrites
  files in place, and an interpreter that lives in the same prefix as the files
  it rewrites rewrites its own loaded modules; the Perl version crashed that way
  during the perl recipe's build, where the freshly built perl had replaced the
  seed perl it had started with. The finalizer is a C program that links nothing
  from the channel. Writing to a new file and renaming it over the original
  would also avoid the crash, at the price of breaking hard links inside a
  package.
- A tier of packages that are known not to be reproducible and are published
  anyway. The channel is kept a fixed point; a non-reproducible package is a
  failure to fix.
- A second prefix.dev channel per pull request as the storage for reuse. The
  free tier allows public channels but they would have to be created and deleted
  through an external account, and an upload from a pull request has to be
  confirmed to work with trusted publishing. Artifacts need none of that. If
  artifact retention ever becomes the limiting factor, revisit this with the
  measured numbers.
