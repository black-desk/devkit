# Devkit channel workspace

This repository builds an independent development-tool conda channel for Linux
x86_64 using Clang/LLVM. `osx-arm64` support and stable release promotion remain
planned work.

The channel uses canonical package names and does not aim to make its toolchain
co-installable with conda-forge's toolchain stack in the same environment.

Package outputs, versions, dependencies and tests are defined by
[`recipes/`](recipes/). [`bootstrap-order.json`](bootstrap-order.json) defines
the closure membership and order. Ordinary build scheduling uses rendered recipe
metadata.

See [usage notes](docs/usage.md) for channel-specific user configuration,
[installation policy](docs/development-layout.md) for the shared layout, and
[package CI](docs/package-ci.md) for stage and artifact operations.

Recipe features use conda-forge as the baseline. Preserve enabled features where
possible; a smaller bootstrap closure alone does not justify disabling them.
Compare actual upstream and conda-forge options before claiming parity. Discuss
necessary reductions and their user-visible impact with the maintainer first.
Design reasons and feature investigations live beside the affected recipes. See
the [packaging guidelines](docs/packaging-guidelines.md) for shared recipe
conventions. Cross-recipe questions remain in the
[open review](docs/recipe-review.md).

Bootstrap validation must cover the complete seed-free build and runtime
dependency closure. Building an ordered list of tools or passing focused package
tests does not establish a self-hosting fixed point.

## Design goals

- Keep the bootstrap fixed-point explicit and auditable.
- Produce native toolchain interfaces that behave like distribution toolchains
  rather than conda-forge's hermetic compiler target.
- Use canonical package names; do not introduce a private package-name prefix.
- Treat external language toolchains as exact build inputs, not as packages that
  every finished application must carry at runtime.
- Derive package dependency graphs from rendered recipe metadata instead of
  maintaining a second graph by hand.
- Rebuild conservatively. Output-equivalence pruning can be added later, but it
  is not part of the initial release policy.
- Separate bootstrap generations from the stable channel so bootstrap changes
  can be validated before users see them.

## Repository layout and graph boundaries

- `recipes/<name>/`: recipe-owned sources, patches, build scripts and tests.
- `bootstrap-order.json`: ordered bootstrap membership.
- `retired-packages.json`: explicitly retired outputs; unlisted removal is
  rejected.
- `bootstrap-order.json`: the closure's build order; update deliberately. It
  carries Perl for the audit the closure's tests run; the closure has no Python.
  `patchelf` is built from source as a closure recipe, because the finalizer
  depends on it and the later bootstrap stages resolve the closure alone.
- `variants.yaml` defines the shared Linux sysroot triplet for recipe builds.
- `scripts/`: bootstrap, ordinary build, graph, validation and publication entry
  points.
- `.github/workflows/`: repository checks and package CI.
- `pixi.toml` and `pixi.lock`: orchestration tools and their locked environment.
- `channels/` and `output/`: generated channels, builds and source caches;
  ignored.

Formatting configuration links into the `.format` submodule. Do not commit
package archives, generated repodata, build directories or tool caches.

Recipes share a flat namespace. Directory names are navigation only; rendered
package outputs are dependency-graph nodes. Multi-output recipes build as atomic
units. Bootstrap cycles are contained in a single generation supernode ordered
by the manifest. Cycles outside it and bootstrap dependencies on ordinary
recipes are rejected.

## Dependency graph tooling

The rendered-recipe graph tooling lives in `scripts/dependency-graph/`. Local
checks and package CI share the `plan` command. It reports every affected output
and verifies deliberate version/build-number changes; it never edits recipes.

Before preparing a PR, run:

```bash
pixi run bash scripts/dependency-graph/graph plan origin/main
pixi run bash scripts/dependency-graph/graph plan --check origin/main
```

The base is the merge base of the requested commit and `HEAD`. The comparison
includes committed, staged, unstaged, and untracked (non-ignored) recipe
changes, so developers can rerun it while adjusting build numbers. `--check`
exits nonzero for missing revisions; without it the report remains available for
planning. Use `--json` for machine-readable output, including old/new versions,
build numbers, and per-output errors. PR CI checks against the current published
channel and solves every recipe in dependency order.

The renderer invokes each recipe with `rattler-build build --render-only`,
without solving or downloading dependencies. It uses the final Linux variant,
maps package outputs to nodes, and reads declared build, host, run,
run-constraint, and test requirements. Declared local run exports contribute
conservative edges from their referenced providers to the exporting package
(self exports add no edge), so provider changes propagate through exporters to
consumers. Ignore rules do not prune this conservative graph. Actual solving,
export application, and version compatibility checks happen during the build.

Impact analysis combines base and working-tree edges, so removing a dependency
cannot hide an affected consumer. Scheduling uses only current edges. Selecting
an output selects all sibling outputs in its recipe; recipes are then sorted as
atomic build units. The explicit bootstrap generation is one unit, internally
ordered by `bootstrap-order.json`. Cycles outside that unit and bootstrap
dependencies on ordinary recipes are rejected.

The existing explicit-root and audit commands remain available:

```bash
pixi run graph-audit
pixi run bash scripts/dependency-graph/graph affected recipes/clang
```

All graph commands accept `--json`. The tool's Python environment is managed
separately by `uv` through `scripts/dependency-graph/pyproject.toml` and
`uv.lock`; Pixi supplies `uv` itself. Channel validation uses Rattler's Conda
version ordering to identify superseded archives.

## Migration plan

The current migration first validates the LLVM bootstrap closure, then its
result-only rebuild, and then all ordinary recipes and affected-build CI.
Default compiler behavior and explicit channel behavior are checked separately.
Unexpected design constraints are discussed before broadening the
implementation.

macOS, release manifests and promotion remain later work. A completed seed build
does not establish a verified self-hosting fixed point.

## Platform and compiler policy

### Linux

Linux uses Clang, LLVM binary tools, LLD, and the Rocky sysroot:

- The closure rebuilds Clang and the LLVM runtimes from the published channel.
- The normal compiler interface integrates with the host distribution by default
  and does not embed a sysroot.
- Channel builds explicitly request the local sysroot, assembler, and linker.
- The current build baseline is glibc 2.28 from Rocky Linux 8.10.

The native target triplet is:

```text
x86_64-pc-linux-gnu
```

The `pc` vendor field intentionally avoids conda-forge's
`x86_64-conda-linux-gnu` target namespace. It does not define a different x86_64
Linux/glibc ABI.

### macOS arm64

`osx-arm64` support is planned, but the platform strategy is still pending. The
compiler, SDK, and minimum host interface choices have not been fixed yet.

## Language toolchain policy

External language toolchains are exact build inputs. Finished applications only
carry them as runtime dependencies when their functionality requires them.

Rust builds use the exact version recorded by `rust-toolchain-lock`, with
build-local Rustup and Cargo state. Do not request floating toolchains such as
`stable`, `nightly`, or an incomplete version. Changing the lock rebuilds its
reverse dependency closure. The scoped LLVM-libgcc preload needed by upstream
Rust tools belongs in the recipe's build subprocesses; installed applications
and package tests use RUNPATH.

Go builds keep module, build and temporary caches local to the source tree and
use the selected channel toolchain without automatic toolchain downloads.
Applications must not ship those caches.

Python tools use package-owned private environments with exact runtime and
transitive dependency pins. Update constraints and source URLs/hashes together.
Keep uv's directory overrides build-local, exclude caches, and test entrypoint,
symlink and receipt relocation at a different prefix. Native wheel tags must
match the selected interpreter and host ABI floor. These packages depend on the
exact Python runtime and are platform-specific rather than `noarch: python`.

## Package installation policy

The [shared layout policy](docs/development-layout.md) defines private runtime
and development directories, versioned headers, metadata and RUNPATH rules.
Explain recipe-specific exceptions beside their implementation.

Target-package builds resolve only against the applicable local stage/ordinary
overlay and the selected devkit channel inputs. Conda-forge is not a target
fallback. The hosted channel must not declare a CEP 42 base or override
relation: rattler-build follows those relations recursively. The locked Pixi
environment is a separate orchestration layer and may use external tools.

## Rebuild and release policy

A pull request validates its merge result against the published channel. Before
building a recipe, CI solves its inputs against the working channel and looks
for a matching fingerprint. A cache miss triggers a build. Keep the version and
build number for input-only changes whose payload and runtime dependencies are
expected to stay equal. Increase the build number when an output with the same
version changes. A new version starts at build 0.

The [package CI reference](docs/package-ci.md#affected-build-planning) describes
revisions, dependency order and publication. The
[dependency graph commands](#dependency-graph-tooling) can check revisions
against a Git base locally.

## Reproducibility

Builds use pinned sources and tools. The build driver uses a fixed absolute path
inside a mount namespace and normalizes archive timestamps. The
[development layout](docs/development-layout.md) describes the installation
prefix and runtime paths. CI independently checks recipes with changed build
fingerprints. The manual audit rebuilds all selected recipes against the
published channel.

## Closure iteration

The published channel is the bootstrap input. `scripts/closure.sh` handles
cycles in the build and host dependencies by running three rounds in
`bootstrap-order.json` order. Each recipe takes an archive with matching inputs
or builds it. The next recipe can use that archive immediately. Round three must
reproduce round two's archive identities, payloads and `depends` before the
channel is sealed as `channels/closure`. The audit is a manual single-round
workflow.

## Running the closure

After installing Pixi, the local entry point is:

```bash
pixi run bash scripts/closure.sh
```

It reads `.build-output/affected-plan.json`; `PLAN_FILE` overrides it. The
published channel is `DEVKIT_CHANNEL` (default `https://prefix.dev/black-desk`).
The iteration reads the fingerprint table from `DEVKIT_FINGERPRINTS` and the
earlier run's archives from `DEVKIT_ORDINARY_CACHE`; both are optional. Each
round records its per-recipe progress in
`.build-output/stage-work/closure/state.json`; `--resume` continues a round and
`--deadline TIME` stops with exit code 75 before a recipe whose estimate would
end after the deadline. `scripts/closure.sh test` runs the smoke checks against
the converged channel. The options, the estimates file and the CI slots are
described in the [package CI reference](docs/package-ci.md#closure-iteration).

The Pixi environment provides `rattler-build`, `rattler-index`, mamba, and the
archive tools required by the scripts. The direct script is also available when
that environment is already active, or when `RATTLER_BUILD` points to a suitable
executable and the remaining tools are on `PATH`:

```bash
./scripts/closure.sh
```

Individual checks are available through:

```bash
pixi run check-result
```

Local channels passed to rattler-build should use an explicit `./` prefix, for
example `./channels/closure`. A bare relative path can be interpreted as a named
remote channel.

### GitHub Actions

Repository checks live in `.github/workflows/checks.yml`. That workflow runs on
pushes to `main`, pull requests, a weekly schedule, and manual dispatch. It runs
the shared generic checks (cleanliness, dependency-update coverage, REUSE
metadata, secret scanning, and PR commit linting), formatting checks backed by
`.format`, the dependency-graph unit tests and the reproducibility audit tests:

```text
pixi run graph-test
pixi run python -m unittest discover -s scripts/reproducibility/tests -p 'test_*.py' -v
```

The audit tests cover `scripts/reproducibility/`, the tooling behind the manual
audit workflow described in the
[package CI reference](docs/package-ci.md#reproducibility-audit).

Package builds live in `.github/workflows/packages.yml`. The plan checks
revisions and orders recipes. PRs check the full graph against the published
channel; main selects affected recipes from the last successfully published
commit. Closure jobs replay the rounds from completed package caches. Ordinary
recipes build in dependency levels. Separate jobs run smoke, installed-package
tests and independent rebuilds. See the
[package CI reference](docs/package-ci.md) for job and artifact details.

Pull requests validate without publishing. Main pushes retain prefix.dev OIDC
trusted publishing after every required build and test succeeds. The workflow
remains independent of repository checks and does not use PREFIX_API_KEY. A
publish leaves out archives already published with the same payload, uploads
only what the channel storage lacks and succeeds only once the channel index
lists every uploaded archive; a rerun of a timed-out publish uploads nothing.
After a successful publish, a cleanup job deletes superseded builds of the same
version. The channel does not support lockfiles or exact build pins on a
superseded build; re-resolve against the channel. Planning and stage outcomes
appear in job summaries. Artifacts are retained for three days, the closure and
ordinary channels for fourteen, and logs remain available through Actions.

The channel's fingerprint table is published as the `devkit-manifest` package.
On main, Plan can read the package cache from a successful run of its merged
pull request with the same tree. The merge resolves inputs again and reuses
archives and reproducibility records by fingerprint.

See [the stage interfaces and artifact protocol](docs/package-ci.md) for input
channels, skip rules, local commands and validation.
`pixi run bash scripts/closure.sh` and `scripts/affected-build.sh BASE_SHA`
remain local one-command entry points using the same independently executable
stages as CI.

## Package splits and compatibility names

Content-bearing packages own complete upstream installations. Where a seed or
consumer requires a split name, provide a file-free compatibility output with an
exact dependency on the content-bearing sibling. Do not reproduce upstream file
splits solely to match package names or introduce file collisions.

Content-bearing build strings use `h<variant-hash>_<build-number>`;
metadata-only interfaces use the `meta_` prefix. Dirty-stage runtime aliases
follow the
[bootstrap compatibility policy](docs/development-layout.md#bootstrap-compatibility).

## Compiler interfaces

Normal Clang invocations use host development files and the host linker. Channel
builds explicitly load `lib/devkit/share/devkit/clang.cfg` with
`--no-default-config`, and opt into private dependency discovery. See
[compiler design](recipes/clang/README.md) for the reasons for these two modes
and [usage notes](docs/usage.md#compiler-modes) for invocation examples.

## Known gaps before stable promotion

- Design and add `osx-arm64` builds; the compiler and SDK strategy is pending.
- Define remote retirement/publication semantics beyond the explicit local
  retirement manifest. Unlisted deletion and rename remain rejected.
- Extend graph rendering to multiple platforms and multiple variants per output.
- Add channel-wide filename collision checks and release promotion.
- Record release provenance as described in the
  [maintenance plan](docs/maintenance-plan.md#channel-metadata-and-retirement).
- Replace current Rocky Linux mirror URLs with immutable vault URLs if archive
  stability requires it.
- Complete LLVM self-hosting and ordinary-package runtime audits, including
  execution on hosts with older system runtimes.
- Define and test the oldest supported host glibc baseline.

## Closure command reference

For individual experiments use `rattler-build build --no-config`, the result
variant file, and explicit local channels: the published channel provides the
closure and a local overlay provides the packages being rebuilt. Index each
output before a dependent build and avoid stale generation archives.

After installing a complete compiler/runtime/sysroot environment, run:

```bash
bash scripts/check-clang-policy.sh INSTALL_PREFIX
bash scripts/check-clang-channel.sh INSTALL_PREFIX
```

The first check requires host GCC development files. The second verifies the
explicit channel configuration without loader overrides.

Stage channels, test scheduling and artifact handoffs are described in the
[package CI reference](docs/package-ci.md). Installed tests compile consumers
against the completed test environment; they must not carry build-stage probe
executables into another stage. Source build-tree tests are separate and honor
`DEVKIT_RUN_TESTS` without reducing final-stage workloads.
