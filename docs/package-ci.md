# Package CI stages

Packages uses one revision-checked plan and schedules the execution work as jobs
that share one reusable job definition, `package-job.yml`: checkout, Pixi, plan,
channel artifacts, one command, and an exit-code status. The plan job has a
90-minute limit. Every bootstrap slot, the smoke job and each ordinary level
have a 360-minute limit.

| Job                 | Input                                                         | Work                                                                                                                      | Output                                        |
| ------------------- | ------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------- |
| plan                | Base commit and checkout                                      | Check revisions, classify and order the selection; fetch the channel's fingerprints and cached archives from earlier runs | build-plan, level-inputs, verification-inputs |
| closure             | Plan, level inputs                                            | Iterate the closure against the published channel, three rounds; take, build and compare each member                      | closure-channel, build cache contributions    |
| smoke               | Plan and closure-channel                                      | Independent package tests, compiler/runtime policy and glibc baseline checks                                              | Job success; input artifact unchanged         |
| Build level N       | Plan, level inputs, previous level, optional closure          | Take or build the recipes of one dependency level and compare what was built                                              | ordinary-level-N                              |
| Assemble            | Plan, final ordinary level, optional closure                  | Place the published builds of retest recipes, complete the manifest and seal                                              | ordinary-channel                              |
| Reproduce closure R | Plan, closure-channel, verification inputs                    | Independently rebuild a closure recipe with changed inputs against the converged channel                                  | Build cache verification record               |
| Test R              | Plan, ordinary-channel, optional closure                      | Installed-package tests of one recipe, built or taken                                                                     | Job success                                   |
| Reproduce R         | Plan, ordinary-channel, optional closure, verification inputs | Independently rebuild an ordinary recipe with changed inputs and compare every output                                     | Build cache verification record               |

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

The published channel is the bootstrap input. The closure is one strongly
connected component through build and host edges, so a change to one member can
change the payloads of the others. `scripts/closure.sh` iterates the recipes of
`bootstrap-order.json` against the published channel in three rounds. Each round
renders every recipe, takes an archive whose fingerprint matches and builds the
rest. Each recipe resolves against the working channel, including earlier
outputs in the same round. The driver refreshes the index before the next recipe
and reindexes the affected platform when an archive changes under the same
filename. Round three must reproduce round two's archive identities, payloads
and `depends`. Its archives are compared with the published channel before it is
sealed as `channels/closure`. Each slot reconstructs this channel from the
published generation and the package cache.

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

- `scripts/closure-state.py` records progress and the previous round's
  signatures within the job. Each new CI slot starts with round one and
  regenerates this state from matching archives.
- `--deadline TIME` stops with exit code 75 before a recipe whose estimate would
  exceed the budget. The estimates live in `scripts/bootstrap-estimates.json`.
  There are three CI slots. If none finishes the three rounds, the final gate
  fails.

## Ordinary build and tests

The planner writes `ordinary_levels` into the plan: the selected ordinary
recipes grouped so that a recipe never depends on a recipe of its own or a later
level. Every dependency kind counts, as in the serial order. Unselected
providers resolve from the public channel.

- One job per level, chained with `needs`. A level runs only after the previous
  level reported `complete`, so a failed or skipped level blocks every later
  level and no recipe resolves against a provider that this run failed to
  rebuild. packages.yml chains nine level jobs; the plan job fails a deeper
  graph instead of dropping levels.
- `scripts/ordinary.sh level N` builds the level with
  `scripts/build-package.sh`, which is the single place that calls
  `rattler-build build`. Package tests (`tests:` sections) are always skipped
  during the build; source build-tree tests stay with the build.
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
- Each level uploads a cumulative channel. The next level takes that artifact
  after the preceding job succeeds. Assemble takes the final planned level,
  re-indexes, completes `stage-packages.txt` and seals the channel. A plan with
  only retests starts Assemble with an empty ordinary channel.
- Assemble selects a Reproduce job for each built recipe with a fingerprint that
  differs from the published table or has no published entry. This includes
  builds whose payload and runtime dependencies remain equal. For example, an
  updated runtime dependency of a build tool changes the fingerprint of a
  package that installs the tool during its build, even if the tool's payload
  matches the published build. A retest-only recipe has no build to verify.
- Reproduce reconstructs the first build's provider overlay and uses the same
  channel priority: that overlay, the closure if selected, then the published
  channel. It builds the whole recipe and requires matching input fingerprints,
  package identities, payloads and run dependencies for all outputs. A cached
  verification applies to the same input fingerprints and output signatures.
  Install tests always run.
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

The Git-based planner used by main and the local commit-based command selects
all outputs of a changed recipe and their direct and transitive build-time,
runtime and constraint consumers. Providers build before consumers and sibling
outputs build together. Selecting one closure member selects the full closure
and its ordinary consumers.

The plan also carries `ordinary_levels`, a partition of the ordinary recipes
into dependency levels for parallel scheduling (see
[Ordinary build and tests](#ordinary-build-and-tests)). Consumers only check
that the levels partition the ordinary recipe list; respecting the edges is the
planner's responsibility.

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
- Global inputs select every recipe: `bootstrap-order.json`,
  `retired-packages.json`, `pixi.toml`, `pixi.lock`, all variants and the build
  driver, `scripts/build-package.sh`, `scripts/build-in-namespace.sh` and
  `scripts/normalize-timestamps.py`. The lock pins rattler-build, whose version
  changes archive layout and the install prefix placeholder, so it requires the
  same deliberate recipe revisions as a variant change.
- Nothing else under `scripts/` selects builds: the workflow, the stage drivers
  and the checks schedule and validate builds without reaching a payload, and
  their own tests and runs validate them. Top-level documentation changes do not
  select builds either.

CI pins Pixi and the setup-pixi action revision. With `pixi.lock` present, that
action defaults to `pixi install --locked`, rejecting a stale lockfile.

For a push to main the base commit is the head of the latest `Packages` run
whose `Publish` job succeeded, and `event.before` only when no such run exists.
A run that is cancelled while queued behind a newer push of main, or that fails
before `Publish`, publishes nothing, and nothing else plans its selection again:
the planner does not read the published channel. On 2026-12-25 the yazi fixes
were published by a run that a documentation merge cancelled in the queue, and
the next run planned a documentation-only diff against `event.before` and
skipped publishing; the cancelled run had to be re-run by hand. Basing the plan
on the last published commit makes the next push pick up whatever the
interrupted run left unpublished.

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

The planner compares revisions against Git and never requires a bump: a build
number is the author's claim that the output changed, and CI verifies it. A new
version starts at build number 0, the number of a version never decreases, and
the build string changes only with the number. Every selected output gets an
action from the planner. One whose identity, the version and the build number,
changed is built, tested and published. One whose identity stayed but whose own
recipe, a global build input or a changed output in its build environment
requires a rebuild is built and must equal the published archive. One that a
change reaches only through its test environment is not rebuilt: the published
archive the plan names is placed in the channel when it is sealed and tested
again. The build environment is the consumer's build and host requirements and
the run requirements of what they install; the test environment is its run and
test requirements and their run closures. The levels cover the outputs that are
built, and the test matrix covers every selected recipe.

A level decides each recipe before building it
(`scripts/dependency-graph/dependency_graph/fingerprints.py`). It renders the
recipe the way the build will, with the solved dependencies, and compares the
fingerprint of the inputs with the published archive of the same identity: the
rendered recipe with its number and string, the recipe's files, the variant, the
build driver and every dependency of the build environment as (kind, name,
version, payload hash). A dependency enters by its payload, so a rebuilt
dependency with the same files does not disturb its consumers; the number is
part of the fingerprint, so a cached archive with a different number cannot be
taken. An equal fingerprint takes the archive from the working channel, the
package cache or the published channel. A cache hit skips the build. Both cached
and freshly built archives are compared with the newest published archive of the
version. A bumped archive that differs in payload or `depends` stays in the
publication manifest and the level continues. An equal archive with a bump fails
verification. An unbumped rebuild that differs stays in the channel so that its
consumers are verified in the same run, and the level fails at its end with the
complete list; `scripts/bump-build-numbers.py` turns that list into the bump for
the next round, which then takes everything else from the cache or the channel.
The stage publication manifest contains the verified new archives, including any
reused from cache. Publishing reads that manifest and leaves equal existing
builds in place.

A change to the build driver, to `variants/` or to one of the global input files
the planner lists selects every output. The cache lookup uses each recipe's
resolved build inputs. The former `scripts/packaging/` helpers are packages now
or ship with the interpreter they serve, so a recipe uses them by depending on
them. See [development-layout.md](development-layout.md#packaging-helpers).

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
  and rebuilt archives. The script builds with the published channel as the only
  channel, using the same variant selection as the pipeline: closure recipes use
  `variants/result.yaml`, noarch closure packages and ordinary recipes use no
  variant config. It then downloads the newest published archive with the same
  name and version, checks its archive checksum, payload and run dependencies
  against the table, and compares the rebuilt payload and run dependencies.
- Each matrix job records its result. The report job uploads `summary.json` and
  `report.md` as `reproducibility-report` and writes the job summary before
  failing if any selected recipe did not match.

The audit's scripts and tests live under `scripts/reproducibility/`. The planner
does not treat them as global inputs, so a change to the audit does not select a
package rebuild; the Checks workflow runs their unit tests.

## Portable handoffs

The plan records selected outputs, dependency order, base and head commits, and
the published generation. Boolean job outputs control closure, ordinary build
and publication scheduling. The test and reproducibility matrices contain the
respective recipe names.

Each channel artifact is a tar.gz containing its channel directory, linux-64 and
noarch package archives and indexes, stage-packages.txt and stage-state.json.
The relative package manifest selects freshly built outputs for independent
package tests. tzdata is a closure recipe, so the channel carries no seed
archive.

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
publishes only its own new packages into channels/ordinary. The level artifacts
`ordinary-level-N` are partial, unsealed copies of channels/ordinary; only the
Assemble job seals and the merge step accepts ordinary-channel. Publishing
verifies and merges those applicable artifacts into channels/result, rejects
colliding archive names and recreates indexes. An archive whose identity the
channel already holds with the same payload is not uploaded again, which makes a
publish of an unchanged tree a no-op; one with another payload is refused,
because the channel would keep a build that differs from the one this tree
verified. Of the rest, the uploader sends only what the channel storage lacks,
so a rerun uploads nothing, and then `scripts/channel-index.py wait` polls the
channel's repodata until every archive of the published manifest is listed;
prefix.dev regenerates the index asynchronously, which took 26 minutes on
2026-12-26, and a solve against a stale index would see the superseded builds.
The Publish job fails after an hour of waiting; rerunning it continues from the
artifacts without building or uploading again. A closure-only build publishes
the closure channel directly; an ordinary-only build publishes only its new
packages. No placeholder artifact is needed for a skipped stage.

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

Plan uploads the fingerprint table and cached archives as `level-inputs` when
the plan selects packages. This upload includes files under
`.build-output/level-inputs`, a hidden directory. Plan and Publish pass
workspace-absolute artifact paths to the graph launcher, which runs from its own
project directory.

## Package caches and publication

Plan downloads the published fingerprint table and package cache artifacts from
recent runs. Main also looks up the successful Packages run of its merged PR,
with the same code tree, and reads its cache. Main resolves its own inputs,
constructs its own working channels and runs the same gates. Installed-package
and closure smoke tests run again.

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
The local ordinary command runs the levels and installed-package tests. For a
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
jobs it covers per-level builds, the recipe-to-archive map and tests run
separately from the build. It also checks the take/build/compare decisions and
the publication merge. Checks also runs the existing dependency graph tests;
actionlint validates workflow syntax and expressions. These checks establish
orchestration behavior, not a completed multi-job bootstrap build. Full builds
remain CI validation.
