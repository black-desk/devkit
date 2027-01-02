# Package CI stages

Packages uses one revision-checked plan and schedules the execution work as jobs
that share one reusable job definition, `package-job.yml`: checkout, Pixi, plan,
channel artifacts, one command, and an exit-code status. The plan job has a
90-minute limit. Every build slot and the smoke job have a 360-minute limit.

| Job                 | Input                                                         | Work                                                                                                 | Output                                        |
| ------------------- | ------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------- | --------------------------------------------- |
| plan                | Checkout and published baseline                               | Check revisions, order recipes and fetch fingerprints and cached archives from earlier runs          | build-plan, level-inputs, verification-inputs |
| closure             | Plan, level inputs                                            | Iterate the closure against the published channel, three rounds; take, build and compare each member | closure-channel, build cache contributions    |
| smoke               | Plan and closure-channel                                      | Independent package tests, compiler/runtime policy and glibc baseline checks                         | Job success; input artifact unchanged         |
| Ordinary build      | Plan, level inputs, optional closure                          | Take or build ready recipes, compare their outputs, add retest packages and seal                     | ordinary-channel, build cache contributions   |
| Reproduce closure R | Plan, closure-channel, verification inputs                    | Independently rebuild a closure recipe with changed inputs against the converged channel             | Build cache verification record               |
| Test R              | Plan, ordinary-channel, optional closure                      | Installed-package tests of one recipe, built or taken                                                | Job success                                   |
| Reproduce R         | Plan, ordinary-channel, optional closure, verification inputs | Independently rebuild an ordinary recipe with changed inputs and compare every output                | Build cache verification record               |

The closure iteration is one call of `closure-stage.yml` with three sequential
rounds; see [Closure iteration](#closure-iteration). The ordinary jobs are
described under [Ordinary build and tests](#ordinary-build-and-tests).

A plan with no bootstrap selection skips closure/smoke. Ordinary then resolves
against its own output overlay and the public devkit channel. With a bootstrap
selection it instead prefers its ordinary overlay, then the converged closure
channel, then the public channel. Conda-forge is never a target fallback. A plan
with no ordinary selection skips the ordinary jobs. A plan with no selected
outputs skips every execution job and publishing.

Ordinary and publication use explicit conditions that permit planned dependency
skips. Failure/cancellation of a required predecessor cannot enable a downstream
job. packages-pass checks each execution job against the plan: expected skips
are accepted, failure/cancellation or unexpected skips fail the gate. It also
requires the status output of the closure stage to be `complete`. Publication
depends on packages-pass succeeding and uses plan only to read build/artifact
selection controls; it cannot start before the final gate passes.

## Closure iteration

The published channel is the bootstrap input. Build and host edges form cycles
in the closure, so a change to a package can affect the inputs used to build it
via other members. `scripts/closure.sh` iterates the recipes of
`bootstrap-order.json` against the published channel in three rounds. Each round
renders every recipe, takes an archive whose fingerprint matches and builds the
rest. Each recipe resolves against the working channel, including earlier
outputs in the same round. The driver refreshes the index before the next recipe
and reindexes the affected platform when an archive changes under the same
filename. Round three must reproduce round two's archive identities, payloads
and `depends`. Its archives are compared with the published channel before it is
sealed as `channels/closure`.

Each closure build slot downloads the published channel once and verifies the
archives against its indexes. The snapshot must match the generation recorded
by Plan and the index digest when Plan records one. All three rounds share this
read-only local fallback for dependency resolution, archive reuse and
comparison. The working channel takes priority. Slots download their own
snapshot and reconstruct the working channel with their package cache. The
snapshot is discarded at the end of the slot.

The sealed channel also provides the Reproduce matrix. It compares round three's
fingerprints with the published table and selects recipes with a new input
fingerprint on any output. The Reproduce job builds against the sealed,
converged channel and compares all recipe outputs and their input fingerprints
with round three. The new archives stay outside the candidate channel. A
verified cache entry can replace this extra build. The round-two to round-three
comparison still uses normal package caching.

Adjust the order in `bootstrap-order.json` when an update needs a different
starting point. For example, placing an updated compiler before a library bumped
because of that compiler lets the compiler use the published library first. Its
build requirements must still allow that version. The third round checks the
resulting channel regardless of the order chosen.

When adding a native recipe to the closure, include it in variant selection in
the closure driver and dependency graph so both use the root `variants.yaml`.
The reproducibility audit derives this selection from the bootstrap order.

The first round using channel shell utilities needs their initial packages in
the published channel, or an earlier recipe that builds them in that round. MPFR
and GNU awk build first against the published toolchain and use the runner's awk
for their configure scripts until the first GNU awk package is published. The
following recipes can then declare the newly built GNU awk. In later rounds the
tools and their consumers use the working generation.

The closure smoke check verifies that the requested tools, including `awk`,
install with their runtime dependencies from the sealed closure channel.

- `scripts/closure-state.py` records progress and the previous round's
  signatures within the job. Each new CI slot starts with round one and
  regenerates this state from matching archives.
- `--deadline TIME` stops with exit code 75 before a recipe whose estimate would
  exceed the budget. The estimates live in `scripts/bootstrap-estimates.json`.
  There are three CI slots. If none finishes the three rounds, the final gate
  fails.

## Ordinary build and tests

The planner writes `ordinary_dependencies`, a recipe-to-provider graph for the
selected ordinary builds. The scheduler runs a recipe once its selected
providers have completed all their outputs. It also accounts for runtime
dependencies pulled in through installed build and host requirements. Unselected
providers resolve from the published channel.

- `ordinary-stage.yml` has three sequential slots. A slot keeps its working
  channel on one runner. By default, two local workers share the runner's CPUs.
  Set `DEVKIT_ORDINARY_WORKERS=1` for a serial local build. The scheduler
  divides the available CPUs through `CPU_COUNT` when recipes can run
  concurrently. A lone ready recipe can use the whole runner.
- Each worker uses `scripts/build-package.sh` and installs a fresh build and
  host environment. The scheduler prepares its local dependency view by
  hardlinking the archives and sidecars of its selected providers. The worker
  uses that view for the cache decision, the build and the fingerprint render.
  Source build-tree tests stay with the build. The `tests:` sections run later.
- After a worker completes, the scheduler records and compares its archives
  before releasing its consumers. Only the scheduler writes the ordinary channel
  manifest.
- Rattler-build activation adds the build environment's `bin` to `PATH` before
  running recipe scripts. Recipes can adjust the search order when a build needs
  a specific tool from the host environment.
- `build-package.sh` runs each build in a user + mount namespace at the fixed
  path `/tmp/devkit-build/out` with `--no-build-id`, so the build prefix and the
  compiler's `SOURCE_FILENAME` do not depend on the real output directory. The
  real output directory is only the export target. `package-job.yml` enables
  unprivileged user namespaces on Ubuntu 24.04 with
  `sysctl -w kernel.apparmor_restrict_unprivileged_userns=0`. The namespace maps
  the calling user to itself and drops the mount capabilities before the build,
  so file permission checks behave normally. Only the calling uid is mapped, so
  `setuid`/`chown` to uid 0 fail with `EINVAL` instead of `EPERM`; libuv's tests
  are patched to accept that.
- A slot has a 320-minute command budget. When it expires, the job uploads the
  completed package cache so the next slot can take matching archives. Builds
  interrupted before their archive and fingerprint are saved are retried. The
  stage fails if a build errors or all slots exhaust their budget.
- The completed slot adds the published builds of retest recipes and seals and
  uploads `ordinary-channel`. It selects a Reproduce job for each built recipe
  with a fingerprint that differs from the published table or has no published
  entry. This includes builds whose payload and runtime dependencies remain
  equal. For example, an updated runtime dependency of a build tool changes the
  fingerprint of a package that installs the tool during its build, even if the
  tool's payload matches the published build. A retest-only recipe has no build
  to verify.
- Reproduce reconstructs the same provider view and uses the same channel
  priority: that overlay, the closure if selected, then the published channel.
  It builds the whole recipe, including its source-tree tests, and requires
  matching input fingerprints, package identities, payloads and run dependencies
  for all outputs. A cached verification applies to the same input fingerprints
  and output signatures. Install tests always run.
- `recipe-packages.txt` maps recipes to their archives, whose names carry a hash
  that the plan does not know. It selects the archives of a recipe for tests and
  is not part of the sealed state.
- One Test job per recipe (`ordinary.sh test R`) runs the installed-package
  tests against the sealed ordinary channel, the tested closure channel when
  bootstrap was selected, and the public channel. Ordinary publication waits for
  these tests through packages-pass.

## Affected-build planning

The planner derives package-output nodes and dependency edges from rendered
recipes, as described in the
[graph tooling guide](../README.md#dependency-graph-tooling). Pull requests
render the merged tree and read package identities and payloads from the
published `devkit-manifest`. A main run can fail before publication, leaving
changes in Git that still have to be accounted for in a later PR. The published
table is shared by the planner and the comparisons after building.

PRs schedule every recipe. Each recipe solves just before its build, when its
providers are available in the working channel. A matching fingerprint takes an
archive and a different or unavailable fingerprint triggers a build. Published
build numbers decide whether the stage should expect matching content or a new
archive. This also allows new providers to be built before solving their
consumers. The closure keeps its three rounds, and the package test jobs run
against the assembled candidate.

The Git-based planner used by the main fallback and the local commit-based
command selects all outputs of a changed recipe and their direct and transitive
build-time, runtime and constraint consumers. Providers build before consumers
and sibling outputs build together. Selecting one closure member selects the
full closure and its ordinary consumers.

The plan's `ordinary_dependencies` graph covers exactly the ordinary build
recipes. Plan validation checks that all provider nodes are present and that the
graph is acyclic.

The Git-based path classifier distinguishes package inputs from documentation
and scheduling tools:

- A recipe's root `README.md` does not select package builds. Other files under
  `recipes/`, including nested Markdown files in source/test trees, select that
  recipe.
- The planner and its tests under `scripts/dependency-graph/` do not select
  builds. Changes still run dependency-graph tests in the Checks workflow.
- The reproducibility audit under `scripts/reproducibility/` does not select
  builds either. It rebuilds and compares through the existing build scripts and
  produces no package payload; its unit tests run in the Checks workflow.
- Changes to `bootstrap-order.json`, `retired-packages.json`, `pixi.toml`,
  `pixi.lock`, the root `variants.yaml` or the build driver select every recipe
  in the Git-based plan. The resolved input fingerprints then determine whether
  existing archives can be taken.
- Nothing else under `scripts/` selects builds: the workflow, the stage drivers
  and the checks schedule and validate builds without reaching a payload, and
  their own tests and runs validate them. Top-level documentation changes do not
  select builds either.

CI pins Pixi and the setup-pixi action revision. With `pixi.lock` present, that
action defaults to `pixi install --locked`, rejecting a stale lockfile.

When a push to main needs to rebuild, Plan uses the last commit whose `Publish`
job succeeded. This includes package changes left unpublished by earlier failed
or cancelled runs. It falls back to `event.before` before the first successful
publish.

The planner accepts removal of outputs explicitly listed in
`retired-packages.json`. A whole recipe may be removed only when all its outputs
are retired. Unlisted removal or rename is rejected; remote channel retirement
and publication semantics remain future work.

A single PR can introduce a provider and its consumers without a published copy
of that provider. Each completed recipe is indexed into the local output channel
before consumers are solved, with strict priority over the published baseline.
If a consumer's constraint excludes the new local provider, the build fails;
update the constraint with the provider. Build and host dependencies are pinned
by minor version (`clang 23.1.*`), so a dependency update reaches its consumers
without editing them, while a minor bump that may break a build still asks for
the edit. Run dependencies that carry an ABI contract stay exact, as do policy
pins such as `sysroot_linux-64 ==2.28`.

Impact analysis conservatively matches local providers by name, regardless of
version constraints. It does not expand the published channel's solved closure
or external run exports. External channel changes alone do not trigger builds.
Multiple variants of one package name remain unsupported.

The planner checks revisions against the published table on PRs and the Git base
on main. For an existing version, the build number can stay the same or
increase, and the build string changes with the number. A new version starts at
build 0. An unchanged version and build number select verification of the
published output. A new identity selects publication, subject to verification.
The Git-based plan can also select only retests when a change reaches a package
through its test environment. The build environment is the consumer's build and
host requirements and the run requirements of what they install. The test
environment is its run and test requirements and their run closures.

A worker decides each recipe before building it
(`scripts/dependency-graph/dependency_graph/fingerprints.py`). It renders the
recipe the way the build will, with the solved dependencies, and compares the
fingerprint of the inputs with the published archive of the same identity: the
rendered recipe with its number and string, the recipe's files, the variant, the
build driver and every dependency of the build environment as (kind, name,
version, payload hash). A dependency enters by its payload, so a rebuilt
dependency with the same files does not disturb its consumers; the number is
part of the fingerprint, so a cached archive with a different number cannot be
taken. An equal fingerprint takes the archive from the working channel, the
package cache or the published channel. Both cached and freshly built archives
are compared with the published build of that version. A bump requires a
difference in payload or `depends`. Keeping the build number requires both to
match. Editing a build-script comment or rearranging equivalent flags changes
the input fingerprint. The rebuilt package can pass at the same build number if
the output still matches and independent verification and tests pass.
Publication keeps the original archive and updates its recorded input
fingerprint in `devkit-manifest`.

An unbumped build with a changed output stays in the working channel so its
consumers can be verified. The ordinary stage reports the packages that need
bumps before sealing. `scripts/bump-build-numbers.py` applies the reported bumps
for the next run.

The `h<hash>` part of a build string identifies variant parameters, rather than
source contents or the complete resolved dependency set; the fingerprint above
is what identifies the inputs of a build.

## Reproducibility audit

`reproducibility-audit.yml` is a manual audit of the published channel. It is
triggered only by `workflow_dispatch` and does not publish or change the
channel. The inputs are the published channel URL (default
`https://prefix.dev/black-desk`) and an optional space-separated recipe list; an
empty list selects every recipe.

- The plan job writes one matrix entry per recipe and validates the published
  fingerprint table against repodata.
- Each audit job checks out the repository, runs
  `scripts/reproducibility/repro-audit.py` for one recipe and uploads its result
  and rebuilt archives. The script runs the recipe build and its source-tree
  tests with the published channel as the only channel. It passes the root
  `variants.yaml` via `--variant-config` for native closure recipes. It then
  downloads the newest published archive with the same name and version, checks
  its archive checksum, payload and run dependencies against the table, and
  compares the rebuilt payload and run dependencies.
- Each matrix job records its result. The report job uploads `summary.json` and
  `report.md` as `reproducibility-report` and writes the job summary before
  failing if any selected recipe did not match.

The audit's scripts and tests live under `scripts/reproducibility/`. The planner
does not treat them as global inputs, so a change to the audit does not select a
package rebuild; the Checks workflow runs their unit tests.

## Portable handoffs

The plan records selected outputs, dependency order, checkout commit, published
generation and the Git base where applicable. Job outputs control closure,
ordinary build and publication scheduling. The test and reproducibility matrices
contain the respective recipe names.

Each channel artifact is a tar.gz containing its channel directory, linux-64 and
noarch package archives and indexes, stage-packages.txt and stage-state.json.
The stage manifest lists archives selected for publication. The recipe map
identifies the archives used by package tests and independent rebuilds.

stage-state.json schema 2 records stage, original checkout commit, plan SHA-256,
closure input SHA-256 (the fingerprint table and the closure inputs), input
state SHA-256 and the relative file names, sizes and hashes. Every consumer
requires a plan for its current checkout. Consumers reject missing, extra or
changed files, incorrect stage/input hashes, and publication inputs from
incompatible stage attempts. Only successfully checked stages are sealed and
uploaded. Tar preserves channel files; installed environments, build trees and
runner absolute paths are not transferred. Artifacts belong to the current
workflow run and transfer the working channels between jobs of that run.

closure-channel contains channels/closure. Ordinary consumes it read-only and
assembles its outputs in channels/ordinary and uploads the sealed
`ordinary-channel` after the build. Publishing verifies and merges those
applicable artifacts into channels/result, rejects colliding archive names and
recreates indexes. It leaves an existing archive in place if the payload and
runtime dependencies match. An existing archive with different contents fails
the publish. The uploader sends only missing archives and waits until repodata
lists every archive in the publish manifest. A retry of a timed-out publication
continues from its artifacts.

The publish job also publishes the channel's fingerprint table as the noarch
package `devkit-manifest`, version `0.<run id>`. Its
`share/devkit/fingerprints.json` merges the previous table with this run's
sidecars and drops superseded builds of uploaded packages. If the channel has no
table, Plan records the published archives and their payload hashes and run
dependencies before any build starts. Published archives acquire an input
fingerprint only once a build has established it and the outputs compare equal.
The same initialization can recover hashes after a missing table. The upload is
refused when the channel already holds a higher build of an uploaded version,
which can happen when another branch was published in the meantime. After a
successful publish, the `channel-cleanup` job deletes superseded builds of the
same version from the manifest of uploaded archives, and every older version of
`devkit-manifest`. The channel does not support lockfiles or exact build pins on
a superseded build.

For the first table, Plan waits for the last main publication to appear in
repodata when the publication manifest artifact is available. The legacy
publisher can finish before prefix.dev refreshes the index. A missing archive
can be skipped during initialization once repodata shows a newer build of its
version.

On pull requests, Plan checks the published table against repodata before using
it. A missing archive can be dropped when a strictly newer version or build of
the same package is still indexed for that platform. Indexed records must agree
with the table, and the newest indexed build of each version must have a table
entry. Plan uses the resulting table for build decisions and cache lookups.

Plan uploads the fingerprint table and cached archives as `level-inputs` when
the plan selects packages. This upload includes files under
`.build-output/level-inputs`, a hidden directory. Plan and Publish pass
workspace-absolute artifact paths to the graph launcher, which runs from its own
project directory.

## Package caches and publication

Main can publish the archived packages from a successful Packages run of its
merged PR. Plan checks the Git tree of the checkout recorded by the PR run,
checks the published manifest generation and a digest of both platform indexes,
and verifies the stage seals against the PR's original plan and each other.
Publish uses the checked archives and fingerprint table. A PR with no new
archives or fingerprints needs no upload. Publish checks the channel index again
and accepts matching additions from its own interrupted upload on a retry.

An unavailable or invalid PR candidate falls back to the main build and test
pipeline. Plan downloads the published fingerprint table and package cache
artifacts from recent runs, including the matching PR's package cache when
available. Main resolves its own inputs and runs the package gates in that case.

The cache stores `.conda` archives and their sidecars by build-input
fingerprint. Several archives with the same filename can coexist under different
fingerprints. A slot with no earlier cache contribution starts with the Plan
inputs. A match goes into the working channel and the job indexes that channel
from its archives. Each job uploads the builds and verification results it
produced, including completed work before an ordinary failure or a soft
deadline. Artifact retention is fourteen days. A runner terminated before it can
upload can only leave artifacts from earlier jobs.

Main and pull requests share the Packages queue. Plan records the published
manifest version used for the build. A retry that skips Plan checks that version
again before using its saved inputs. Re-run all jobs if the version changed.
Successful jobs replace their plan and channel artifacts on a full rerun. The
full published-channel reproducibility audit stays manually triggered.

## Channel snapshot releases

The Channel snapshot workflow runs at 03:23 UTC on the first day of January,
March, May, July, September and November. Run it manually from `main` for an
extra snapshot. Each Release keeps the archives for every build listed in
`linux-64` and `noarch`, including `devkit-manifest`, the full channel indexes
and channel notices. The snapshot uses the monolithic indexes so it can be used
without the prefix.dev shard CDN.

The downloader verifies each archive against its indexed SHA-256 and checks the
channel metadata again after the download. If the channel changes during the
download, rerun the workflow. Releases use a `channel-snapshot-` tag and remain
available until explicitly deleted.

Download all numbered parts and `SHA256SUMS` from the same Release into an empty
directory. Verify the parts and extract the channel.

```bash
sha256sum -c SHA256SUMS &&
  cat channel.tar.zst.part-* | zstd -dc | tar -xf -
```

Use the extracted `channel/` directory as a local Conda channel or take the
original package archives from the relevant subdirectory.

## Local entry points

The complete local commands remain available:

```bash
pixi run bash scripts/affected-build.sh BASE_SHA
```

affected-build.sh runs planning, builds and verifies the closure in three
rounds, tests it, runs the ordinary builds and assembles the result channel. For
individual stages use a previously generated plan:

```bash
export PLAN_FILE="$PWD/.build-output/affected-plan.json"
pixi run bash scripts/affected-plan.sh BASE_SHA
pixi run bash scripts/closure.sh
pixi run bash scripts/closure.sh --resume
pixi run bash scripts/closure.sh test
pixi run bash scripts/build-ordinary.sh
```

To generate the PR plan locally, download the published table and give the same
file to the planner and the build stages.

```bash
export DEVKIT_FINGERPRINTS="$PWD/.build-output/fingerprints.json"
pixi run bash scripts/dependency-graph/graph fingerprints fetch-manifest \
  --channel https://prefix.dev/black-desk --output "$DEVKIT_FINGERPRINTS"
pixi run bash scripts/affected-plan.sh --published-table "$DEVKIT_FINGERPRINTS"
```

A round that stopped at its deadline or failed on one recipe continues locally
with the same commit and plan:

```bash
pixi run bash scripts/closure.sh --resume --deadline "$(date -u -d '+4 hours' +%Y-%m-%dT%H:%M:%SZ)"
```

Without `--resume`, a round starts from scratch and replaces any earlier state.
The local ordinary command runs the scheduler and installed-package tests. For a
local independent rebuild, run
`pixi run bash scripts/ordinary.sh reproduce RECIPE` or
`pixi run bash scripts/closure.sh reproduce RECIPE` after sealing the respective
channel.

## Validation

pixi run pipeline-test exercises real stage scripts with fake build/solver
commands, without downloads or compiler work. It covers stage channel selection,
upstream test flags, deferred independent tests, fresh-runner input
availability, retry isolation, corrupted artifacts, commit/plan/seed mismatches,
ordinary-only and closure-plus-ordinary paths, publication assembly, mixed stage
attempts, planning outputs and failure/cancellation/skip propagation. For the
closure iteration it covers the round state, taking an archive from an earlier
round, the deadline exit code and rejecting a foreign plan. For the ordinary
jobs it covers ready-queue scheduling, the recipe-to-archive map and tests run
separately from the build. It also checks the take/build/compare decisions and
the publication merge. Checks also runs the existing dependency graph tests;
actionlint validates workflow syntax and expressions. These checks establish
orchestration behavior, not a completed multi-job bootstrap build. Full builds
remain CI validation.
