# Package CI stages

Packages uses one revision-checked plan and schedules the execution work as jobs
that share one reusable job definition, `package-job.yml`: checkout, Pixi, plan,
channel artifacts, one command, and an exit-code status. The plan job has a
30-minute limit. Every bootstrap slot, the smoke job and each ordinary level
have a 360-minute limit.

| Job           | Input                                                          | Work                                                                                                                                                                           | Output                                     |
| ------------- | -------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------ |
| plan          | Base commit and checkout                                       | Check revisions, classify and order the selection; fetch the channel's fingerprints and the latest earlier run's archives; on main, adopt the channels of the pull request run | build-plan, level-inputs, adopted channels |
| dirty         | Plan and seed-packages.tsv                                     | Fetch/check seed; build with dirty preferred over seed; stage checks                                                                                                           | dirty-channel, dirty work artifacts        |
| result        | Plan and dirty-channel                                         | Build using only complete dirty; stage checks                                                                                                                                  | result-channel, result work artifacts      |
| selfhost      | Plan and result-channel                                        | Build using only immutable result; full upstream suites; closure check                                                                                                         | selfhost-channel, selfhost work artifacts  |
| smoke         | Plan and selfhost-channel                                      | Independent package tests, compiler/runtime policy and glibc baseline checks                                                                                                   | Job success; input artifact unchanged      |
| Build level N | Plan, level inputs, earlier ordinary levels, optional selfhost | Take or build the recipes of one dependency level and compare what was built                                                                                                   | ordinary-level-N                           |
| Assemble      | Plan, all ordinary levels, optional selfhost                   | Place the published builds of retest recipes, merge the levels, complete the manifest, seal                                                                                    | ordinary-channel                           |
| Test R        | Plan, ordinary-channel, optional selfhost                      | Installed-package tests of one recipe, built or taken                                                                                                                          | Job success                                |

Each bootstrap stage (dirty, result, selfhost) is one call of
`bootstrap-stage.yml` with up to three sequential slots; see
[Resumable bootstrap stages](#resumable-bootstrap-stages). The ordinary jobs are
described under [Ordinary build and tests](#ordinary-build-and-tests).

Dirty and result are intended to skip upstream suites and independent package
tests. JsonCpp still runs post-build unit tests in these stages; see the
[unresolved test-gating finding](recipe-review.md#stage-test-gating). Selfhost
retains all upstream workloads, including the full zstd fuzzer. Its packaged
recipe tests run in smoke after the complete selfhost channel is available.
Dirty/result retain existing channel closure/compiler/runtime checks. Selfhost
checks solver closure before handing off; smoke performs its full channel
checks.

A plan with no bootstrap selection skips dirty/result/selfhost/smoke. Ordinary
then resolves against its own output overlay and the public devkit channel. With
a bootstrap selection it instead prefers its ordinary overlay, then the tested
selfhost channel, then the public channel. Conda-forge is never a target
fallback. A plan with no ordinary selection skips the ordinary jobs. A plan with
no selected outputs skips every execution job and publishing.

Ordinary and publication use explicit conditions that permit planned dependency
skips. Failure/cancellation of a required predecessor cannot enable a downstream
job. packages-pass checks each execution job against the plan: expected skips
are accepted, failure/cancellation or unexpected skips fail the gate. It also
requires the status output of each required bootstrap stage to be `complete`.
Publication depends on packages-pass succeeding and uses plan only to read
build/artifact selection controls; it cannot start before the final gate passes.

## Resumable bootstrap stages

`scripts/bootstrap.sh` is the stage driver. It builds the recipes of
`bootstrap-order.json` one after another and records its progress in
`state.json` under `.build-output/stage-work/<channel>/`, managed by
`scripts/stage-state.py`. The file is unrelated to the sealed `stage-state.json`
inside a channel.

- Per recipe: `pending`, `done` or `failed`, the attempt count, the wall-clock
  duration of the last attempt and, for a done recipe, the published archives
  with size and SHA-256. Durations belong to the stage, because the same recipe
  runs different workloads in different stages.
- `--resume` continues a stage of the same commit. It refuses a state that
  belongs to another stage, commit or plan, and checks every done recipe's
  archives against the channel before skipping it. A failed or interrupted
  recipe is rebuilt from scratch; build trees are never carried.
- `--deadline TIME` stops the stage with exit code 75 before starting a recipe
  whose estimate would end after TIME. Exit codes: `0` complete, `75` incomplete
  but healthy, anything else failed. A started recipe is never interrupted: the
  job timeout would kill the job before it can upload.
- `scripts/bootstrap-estimates.json` holds the per-stage estimates in minutes
  and the safety margin. The current values are placeholders taken from the
  measurements in the maintenance plan. After a stage has run once, replace its
  entry with the durations that `state.json` recorded. This prints the entry to
  paste; keep outliers as explicit recipe entries:

  ```bash
  python3 scripts/stage-state.py estimates \
    --work .build-output/stage-work/<channel>
  ```

`state.json` does not fingerprint recipe inputs. A resume assumes the same
commit of the same run. This holds because CI restores work only from artifacts
of the current workflow run (`scripts/fetch-stage-work.py` selects the newest
`<stage>-work-<attempt>-<slot>` artifact that precedes the job); a state that
outlives its run, for example in durable storage, needs an input check before a
done entry may be trusted.

In CI, each stage runs as three slots:

- Slot 1 starts the stage with a deadline 320 minutes after the build begins,
  well below the 360-minute job limit, so that the stage checks and the upload
  still fit.
- A slot that reports `incomplete` is followed by the next slot, which downloads
  the input channel and the previous work artifact and resumes. A slot that
  fails ends the stage as failed.
- Every slot uploads its work artifact, also after an incomplete or failed run.
  A rerun of a failed slot therefore continues from its own earlier artifact of
  the same run. Result and Selfhost also extract the previous stage's sealed
  input channel into a separate directory on every attempt.
- The stage is `complete` when any slot finished it, otherwise `incomplete`. The
  next stage runs only after `complete`; packages-pass fails an `incomplete`
  stage, so running out of slots is a failure even though every slot job
  succeeded.

A work artifact is one tar.gz with `state.json` and the published channel, and
nothing from `output/`. It exists only inside its run and is retained for three
days like every other artifact.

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
- Each level uploads its partial channel. The Assemble job merges all levels,
  re-indexes, completes `stage-packages.txt` and seals the channel. The seal
  fails when any selected recipe has no archive, so a level that did not run
  cannot publish a partial channel.
- `recipe-packages.txt` maps recipes to their archives, whose names carry a hash
  that the plan does not know. It selects the archives of a recipe for tests and
  is not part of the sealed state.
- One Test job per recipe (`ordinary.sh test R`) runs the installed-package
  tests against the sealed ordinary channel, the tested selfhost channel when
  bootstrap was selected, and the public channel. Ordinary publication waits for
  these tests through packages-pass.

## Affected-build planning

The planner derives package-output nodes and dependency edges from rendered
recipes, as described in the
[graph tooling guide](../README.md#dependency-graph-tooling). It selects all
outputs of a changed recipe and their direct and transitive build-time, runtime
and constraint consumers. Providers build before consumers; sibling outputs
build together. Bootstrap members form one generation: selecting one selects the
complete generation and its ordinary consumers.

The plan also carries `ordinary_levels`, a partition of the ordinary recipes
into dependency levels for parallel scheduling (see
[Ordinary build and tests](#ordinary-build-and-tests)). Consumers only check
that the levels partition the ordinary recipe list; respecting the edges is the
planner's responsibility.

The path classifier distinguishes package inputs from documentation and
scheduling tools:

- A recipe's root `README.md` does not select package builds. Other files under
  `recipes/`, including nested Markdown files in source/test trees, select that
  recipe.
- The planner and its tests under `scripts/dependency-graph/` do not select
  builds. Changes still run dependency-graph tests in the Checks workflow.
- The reproducibility audit under `scripts/reproducibility/` does not select
  builds either. It rebuilds and compares through the existing build scripts and
  produces no package payload; its unit tests run in the Checks workflow.
- Global inputs select every recipe: `bootstrap-order.json`,
  `seed-packages.tsv`, `retired-packages.json`, `pixi.toml`, `pixi.lock`, all
  variants and the build driver, `scripts/build-package.sh`,
  `scripts/build-in-namespace.sh` and `scripts/normalize-timestamps.py`. The
  lock pins rattler-build, whose version changes archive layout and the install
  prefix placeholder, so it requires the same deliberate recipe revisions as a
  variant change.
- Nothing else under `scripts/` selects builds: the workflow, the stage drivers
  and the checks schedule and validate builds without reaching a payload, and
  their own tests and runs validate them. Top-level documentation changes do not
  select builds either.

CI pins Pixi and the setup-pixi action revision. With `pixi.lock` present, that
action defaults to `pixi install --locked`, rejecting a stale lockfile.

The base commit of a plan is the PR's base branch commit. For a push to main it
is the head of the latest `Packages` run whose `Publish` job succeeded, and
`event.before` only when no such run exists. A run that is cancelled while
queued behind a newer push of main, or that fails before `Publish`, publishes
nothing, and nothing else plans its selection again: the planner does not read
the published channel. On 2026-12-25 the yazi fixes were published by a run that
a documentation merge cancelled in the queue, and the next run planned a
documentation-only diff against `event.before` and skipped publishing; the
cancelled run had to be re-run by hand. Basing the plan on the last published
commit makes the next push pick up whatever the interrupted run left
unpublished.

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
latest earlier run of the branch or the published channel. A cache hit skips the
build. Both cached and freshly built archives are compared with the newest
published archive of the version. A bumped archive that differs in payload or
`depends` stays in the publication manifest and the level continues. An equal
archive with a bump fails verification. An unbumped rebuild that differs stays
in the channel so that its consumers are verified in the same run, and the level
fails at its end with the complete list; `scripts/bump-build-numbers.py` turns
that list into the bump for the next round, which then takes everything else
from the cache or the channel. The stage publication manifest contains the
verified new archives, including any reused from cache. Publishing reads that
manifest and leaves equal existing builds in place.

A change to the build driver, to `variants/` or to one of the global input files
the planner lists selects every output and changes the bootstrap cache key. The
cache key also covers the workflow, because that file pins the runner image
label and the Pixi version. The former `scripts/packaging/` helpers are packages
now or ship with the interpreter they serve, so a recipe uses them by depending
on it; see [development-layout.md](development-layout.md#packaging-helpers).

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

The small boolean controls bootstrap_required, bootstrap_build_required,
ordinary_required and build_required are GitHub job outputs. bootstrap_required
still means the plan needs a selfhost channel; bootstrap_build_required means
that channel must be compiled rather than restored from cache. The plan job also
exports bootstrap_cache_key. The complete affected-plan.json is an artifact
containing the selected outputs, dependency order, revision validation,
base/head commits and ordered deduplicated ordinary recipe list. Every consumer
reads this same file instead of recomputing the plan.

Each channel artifact is a tar.gz containing its channel directory, linux-64 and
noarch package archives and indexes, stage-packages.txt and stage-state.json.
The relative package manifest selects freshly built outputs for independent
package tests; seed tzdata is carried in the channel but is not an upstream test
output. Dirty alone downloads seed; subsequent jobs carry tzdata from their
input channel. Dirty compatibility uses public SONAME aliases only; GNU libgcc
remains a seed dependency beside private LLVM-libgcc. No seed-libgcc variant is
generated.

stage-state.json schema 2 records stage, original checkout commit, plan/seed
manifest SHA-256, bootstrap input SHA-256, input state SHA-256 and the relative
file names, sizes and hashes. Every consumer requires a plan for its current
checkout. Bootstrap channels are reusable across commits and plans only when
their bootstrap input hash matches; ordinary outputs remain bound to the exact
current commit and plan. Consumers reject missing, extra or changed files,
incorrect stage/seed/input hashes, and publication inputs from incompatible
stage attempts. Only successfully checked stages are sealed and uploaded. Tar
preserves channel files; installed environments, build trees and runner absolute
paths are not transferred. Artifacts belong to the current workflow run and are
retained for three days; `selfhost-channel` and `ordinary-channel` for fourteen,
because a merge adopts them across runs (see
[Reusing the pull request run after the merge](#reusing-the-pull-request-run-after-the-merge)).
Pixi's existing orchestration cache remains optional; it is not a channel
handoff.

Bootstrap work artifacts are a separate kind of artifact: a driver state next to
an unsealed or sealed channel, used only to resume a stage of the same run (see
[Resumable bootstrap stages](#resumable-bootstrap-stages)). They are never a
publication input.

selfhost-channel contains channels/result-rebuild. Ordinary consumes it
read-only and publishes only its own new packages into channels/ordinary. The
level artifacts `ordinary-level-N` are partial, unsealed copies of
channels/ordinary; only the Assemble job seals and the merge step accepts
ordinary-channel. Publishing verifies and merges those applicable artifacts into
channels/result, rejects colliding archive names and recreates indexes. An
archive whose identity the channel already holds with the same payload is not
uploaded again, which makes a publish of an unchanged tree a no-op; one with
another payload is refused, because the channel would keep a build that differs
from the one this tree verified. Of the rest, the uploader sends only what the
channel storage lacks, so a rerun uploads nothing, and then
`scripts/channel-index.py wait` polls the channel's repodata until every archive
of the published manifest is listed; prefix.dev regenerates the index
asynchronously, which took 26 minutes on 2026-12-26, and a solve against a stale
index would see the superseded builds. The Publish job fails after an hour of
waiting; rerunning it continues from the artifacts without building or uploading
again. A bootstrap-only build publishes selfhost directly; an ordinary-only
build publishes only its new packages. No placeholder artifact is needed for a
skipped stage.

The publish job also publishes the channel's fingerprint table as the noarch
package `devkit-manifest`, version `0.<run id>`: the previous table with the
sidecars of this run's archives merged in, and the superseded builds of the
uploaded packages removed, which is what the cleanup deletes. If the channel has
no table, Plan records the published archives and their payload hashes and run
dependencies before any build starts. Published archives acquire an input
fingerprint only once a build has established it and the outputs compare equal.
The same initialization can recover hashes after a missing table. Archives from
the staged bootstrap have their contents recorded without a build fingerprint.
The upload is refused when the channel already holds a higher build of an
uploaded version, which can happen when another branch was published in the
meantime. After a successful publish, the `channel-cleanup` job deletes
superseded builds of the same version from the manifest of uploaded archives,
and every older version of `devkit-manifest`. The channel does not support
lockfiles or exact build pins on a superseded build.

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

## Reusing completed bootstrap builds

`scripts/bootstrap-fingerprint.py` hashes the entire bootstrap closure as one
unit. The key `bootstrap-v1-linux-64-<SHA256>` includes:

- Bootstrap membership/order and every file under each member recipe, including
  patches, tests, build scripts and vendored inputs.
- Literal local source paths referenced by those recipes, including sources
  outside their own recipe directory.
- Seed manifest, Pixi manifest/lock, all variants, repository scripts and the
  package workflow (including runner label, pinned actions and Pixi version).
- Git ignore/submodule configuration and retired package policy when present.

Names, executable bits and file bytes contribute to the hash. Commit IDs,
ordinary recipe contents, the top-level README, `docs/` and ignored generated
output do not, unless referenced as local sources. Documentation inside a
bootstrap recipe directory, including its root `README.md`, does contribute.
This differs from build selection: a recipe README change alone selects no
build, but can invalidate the cache when a later change selects bootstrap.
Script changes are deliberately conservative: even changes to orchestration
checks invalidate the cache. New non-ignored inputs count before being
committed, matching local planner behavior. Unsupported templated local paths,
symlinks or submodule inputs fail closed instead of silently omitting their
content; extend the fingerprint reader before introducing those inputs. The
runner label is hashed, not GitHub's changing image contents. Bump the
fingerprint/cache version when an external environment or policy change requires
a forced rebuild.

When bootstrap is selected, plan restores only an exact cache key, extracts the
selfhost channel and validates its input hash plus every sealed file checksum.
An invalid restored channel fails planning; it cannot be published. A valid hit
is uploaded as this run's normal selfhost-channel artifact.
Dirty/result/selfhost are intentionally skipped, while smoke still executes the
independent package tests and channel checks. Ordinary builds and publication
then follow the same artifact handoffs as a fresh build. The final gate
distinguishes those planned compilation skips from failed or unexpectedly
skipped tests.

On a miss, all three compilation stages run normally. Smoke saves the archived
selfhost channel through actions/cache/save only after all its tests succeed,
before ordinary builds run. A later ordinary-package failure therefore leaves a
usable bootstrap cache for the next run. No dirty/result partial stages, build
trees or installed environments are cached. Cache eviction or unavailable cache
entries simply trigger a full rebuild. There are no restore-key fallbacks.
GitHub's normal branch scope applies: a PR can read default-branch caches and
its own PR caches, but a cache saved by a PR is not shared with main or other
PRs. Pixi's existing environment cache remains separate.

An ordinary-only plan still uses the published channel and does not restore or
rebuild bootstrap. Local entry points always perform their requested stages;
GitHub cache lookup/save is confined to the workflow.

## Reusing the pull request run after the merge

A merge triggers a second complete build although the pull request already built
and tested the same inputs: for a change to the closure or to a global input
that is about five hours on the request and five more on `main`. On a push to
`main`, the Plan job therefore looks for a run to adopt:

- `scripts/adopt-pull-request-run.py` resolves the pushed commit to its pull
  request with `gh api repos/<repo>/commits/<sha>/pulls`, which covers merge,
  squash and rebase commits, and requires the pushed tree to equal the head of
  the pull request. It takes the latest successful Packages run of that head and
  checks that the run still holds every artifact the plan needs:
  `selfhost-channel` when the plan selects bootstrap, `ordinary-channel` when it
  selects ordinary recipes. Anything else is recorded in the step summary and
  leaves a complete build.
- The Plan job downloads those artifacts across runs with
  `actions/download-artifact` (`run-id` and `github-token`) and runs
  `scripts/channel-artifact.py adopt`. The adoption checks each channel against
  its own seal, including the bootstrap input hash of the selfhost channel, and
  requires the archives to be exactly the plan's selection, so the merge
  publishes nothing this commit did not select. It then seals the ordinary
  channel to the pushed commit and plan like a channel built here. A rejection
  is a complete build, not a failed run.
- With an adoption, the bootstrap stages and every ordinary level are skipped.
  Smoke and the installed-package tests still run against the adopted channels,
  and Publish merges and uploads them. The final gate requires an adoption and a
  bootstrap build to be exclusive.

The published binary then comes from the pull request's run rather than from a
build of the merge commit. The tree condition is what makes that acceptable: the
recipes, scripts and workflow that built it are the ones the merge contains.
Relaxing it would publish binaries that no reviewed code built.

Adoption is all-or-nothing per stage. When the plan of the merge selects a
package that the pull request run did not build, for example because another
pull request was published in between, the whole stage is rebuilt; the levels
then still take every package whose fingerprint matches.

## Local entry points

The complete local commands remain available:

```bash
pixi run bootstrap
pixi run bash scripts/affected-build.sh BASE_SHA
```

Standalone bootstrap writes .build-output/bootstrap-plan.json and runs the same
four stage commands, promoting selfhost output after tests. affected-build.sh
runs planning, the required stages and ordinary builds, then assembles result.
For individual stages use a previously generated plan:

```bash
export PLAN_FILE="$PWD/.build-output/affected-plan.json"
pixi run bash scripts/affected-plan.sh BASE_SHA
pixi run bash scripts/bootstrap.sh dirty
pixi run bash scripts/bootstrap.sh result
pixi run bash scripts/bootstrap.sh selfhost
pixi run bash scripts/bootstrap.sh test
pixi run bash scripts/build-ordinary.sh
```

Each stage resets only its own output. A failed input validation leaves the
existing destination untouched. Source caches retain stable output/<recipe>
paths locally; each recipe still starts with a clean build tree.

A stage that stopped at its deadline or failed on one recipe continues locally
with the same commit and plan:

```bash
pixi run bash scripts/bootstrap.sh dirty --resume
pixi run bash scripts/bootstrap.sh result --resume --deadline "$(date -u -d '+4 hours' +%Y-%m-%dT%H:%M:%SZ)"
```

Without `--resume`, a stage starts from scratch and replaces any earlier state.
`all` and `test` take neither option. To repeat the CI handoff, pack the work
directory and restore it elsewhere:

```bash
python3 scripts/stage-state.py pack --work .build-output/stage-work/dirty \
  --channel-dir channels/dirty --output dirty-work.tar.gz
python3 scripts/stage-state.py unpack --tarball dirty-work.tar.gz \
  --state-dir .build-output/stage-work/dirty --channel-dir channels/dirty
```

build-ordinary.sh remains the serial local build: every level in order, then the
package tests, then sealing. Only the build driver is a planner input; a change
to the orchestration scripts requests nothing and is validated by its own tests
and runs.

## Validation

pixi run pipeline-test exercises real stage scripts with fake build/solver
commands, without downloads or compiler work. It covers stage channel selection,
upstream test flags, deferred independent tests, fresh-runner input
availability, retry isolation, corrupted artifacts, commit/plan/seed mismatches,
ordinary-only and bootstrap-plus-ordinary paths, publication assembly, mixed
stage attempts, planning outputs and failure/cancellation/skip propagation. For
the resumable driver it covers recorded state and durations, skipping done
recipes, rebuilding failed ones, rejecting foreign state and damaged channels,
deadline exit codes, work packing and the artifact selection of a resume. For
the ordinary jobs it covers per-level builds, the recipe-to-archive map and
tests run separately from the build. It also checks fingerprint invalidation,
cross-commit cached selfhost testing and ordinary publication, and cache-hit
compilation skips without skipping tests. Checks also runs the existing
dependency graph tests; actionlint validates workflow syntax and expressions.
These checks establish orchestration behavior, not a completed multi-job
bootstrap build. Full builds remain CI validation.
