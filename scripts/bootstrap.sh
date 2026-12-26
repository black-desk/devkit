#!/usr/bin/env bash
set -euo pipefail

# Run the complete bootstrap:
#   seed -> dirty toolchain -> result toolchain -> result self-host rebuild
#
# The script deliberately publishes each stage into its channel before the
# next stage resolves dependencies.  This keeps the dependency graph the same
# as a clean invocation of rattler-build rather than relying on stale output
# directories as implicit channels.
#
# Every build stage keeps scripts/stage-state.py state in its work directory.
# "--resume STAGE" continues an interrupted stage of the same commit: recipes
# marked done are skipped, everything else is rebuilt from scratch.
#
# "--deadline TIME" stops a stage with exit code 75 before a recipe whose
# estimate would end after TIME, so the job can still publish its work. Exit
# codes: 0 complete, 75 incomplete but healthy, anything else failed.

ROOT="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_ROOT="$ROOT/output"
BOOTSTRAP_ORDER="$ROOT/bootstrap-order.json"
STAGE_STATE_DIR="${STAGE_STATE_DIR:-$ROOT/.build-output/stage-work}"
ESTIMATES="${BOOTSTRAP_ESTIMATES:-$ROOT/scripts/bootstrap-estimates.json}"

usage() {
  echo 'usage: bootstrap.sh [all|dirty|result|selfhost|test] [--resume] [--deadline TIME]' >&2
  [[ $# == 0 ]] || echo "error: $1" >&2
  exit 2
}

MODE=
RESUME=0
DEADLINE=''
while (($#)); do
  case "$1" in
    --resume) RESUME=1 ;;
    --deadline)
      (($# >= 2)) || usage "--deadline needs a time"
      if ! DEADLINE="$(date -d "$2" +%s 2>/dev/null)"; then
        usage "unparsable deadline: $2"
      fi
      shift
      ;;
    all | dirty | result | selfhost | test)
      [[ -z "$MODE" ]] || usage "stage given twice: $MODE and $1"
      MODE="$1"
      ;;
    *) usage "unknown argument: $1" ;;
  esac
  shift
done
MODE="${MODE:-all}"
if ((RESUME)); then
  # Only a build stage keeps state. "all" always starts from the seed and
  # "test" repeats the installed-package tests, which are not resumable.
  [[ "$MODE" =~ ^(dirty|result|selfhost)$ ]] ||
    usage "--resume applies to one of dirty, result or selfhost, not $MODE"
fi
if [[ -n "$DEADLINE" ]]; then
  [[ "$MODE" =~ ^(dirty|result|selfhost)$ ]] ||
    usage "--deadline applies to one of dirty, result or selfhost, not $MODE"
fi
export PLAN_FILE="${PLAN_FILE:-$ROOT/.build-output/affected-plan.json}"
if [[ "$MODE" == all ]]; then
  # Standalone local bootstrap has no diff or ordinary-package plan.
  export PLAN_FILE="$ROOT/.build-output/bootstrap-plan.json"
  mkdir -p "${PLAN_FILE%/*}"
  jq --arg head "$(git -C "$ROOT" rev-parse HEAD)" '{
    schema: "devkit-standalone-bootstrap-plan-v1", head_sha: $head,
    base_sha: $head, valid: true, bootstrap_required: true,
    ordinary_recipes: [], ordinary_levels: [],
    selected: [.[] | {recipe: ("recipes/" + .), bootstrap: true}]
  }' "$BOOTSTRAP_ORDER" >"$PLAN_FILE"
  for stage in dirty result selfhost test; do
    bash "$ROOT/scripts/bootstrap.sh" "$stage"
  done
  python3 "$ROOT/scripts/channel-artifact.py" merge --plan "$PLAN_FILE" \
    --channel "$ROOT/channels/result" --input selfhost "$ROOT/channels/result-rebuild"
  echo "bootstrap complete: $ROOT/channels/result"
  exit 0
fi
python3 "$ROOT/scripts/channel-artifact.py" validate-plan --plan "$PLAN_FILE"
[[ "$(jq -r '.bootstrap_required' "$PLAN_FILE")" == true ]] || {
  echo 'error: plan does not request bootstrap' >&2
  exit 1
}

clean_build_output() {
  local output_dir="$1"
  [[ -d "$output_dir" ]] || return 0
  python3 "$ROOT/scripts/clean-build-outputs.py" "$output_dir"
}

if [[ -n "${RATTLER_BUILD:-}" ]]; then
  RBT="$RATTLER_BUILD"
elif command -v rattler-build >/dev/null 2>&1; then
  RBT="$(command -v rattler-build)"
else
  printf 'error: rattler-build not found in PATH; set RATTLER_BUILD to its absolute path\n' >&2
  exit 1
fi

for tool in "$RBT" rattler-index mamba jq; do
  if [[ "$tool" == */* ]]; then
    [[ -x "$tool" ]] || {
      printf 'error: executable not found: %s\n' "$tool" >&2
      exit 1
    }
  elif ! command -v "$tool" >/dev/null 2>&1; then
    printf 'error: required tool not found: %s\n' "$tool" >&2
    exit 1
  fi
done

declare -a BOOTSTRAP_RECIPES
read_bootstrap_order() {
  jq -e '
    type == "array" and
    length > 0 and
    all(.[]; type == "string" and length > 0) and
    length == (unique | length)
  ' "$BOOTSTRAP_ORDER" >/dev/null || {
    printf 'error: %s must be a non-empty array of unique recipe names\n' \
      "$BOOTSTRAP_ORDER" >&2
    exit 1
  }

  mapfile -t BOOTSTRAP_RECIPES < <(jq -r '.[]' "$BOOTSTRAP_ORDER")
  local recipe
  for recipe in "${BOOTSTRAP_RECIPES[@]}"; do
    [[ "$recipe" != */* && -f "$ROOT/recipes/$recipe/recipe.yaml" ]] || {
      printf 'error: bootstrap recipe not found: %s\n' "$recipe" >&2
      exit 1
    }
  done
}

build() {
  local recipe="$1" variant="$2" output="$3" channel="$4"
  shift 4
  local -a variant_args=()
  [[ -z "$variant" ]] || variant_args=(--variant-config "$ROOT/variants/$variant.yaml")
  # Sidecars of this stage and of the input channel hold the payload hashes of
  # the dependencies; the published manifest is added by the environment when
  # the Plan job fetched it.
  DEVKIT_FINGERPRINT_TABLES="${DEVKIT_FINGERPRINTS:-} $ROOT/channels/$channel ${input_channel_dir:-}" \
    DEVKIT_RUN_TESTS="$RUN_UPSTREAM_TESTS" bash "$ROOT/scripts/build-package.sh" \
    --recipe "$recipe" --output-dir "$BUILD_ROOT/$output" "${variant_args[@]}" -- "$@"
}

publish() {
  local output="$1" channel="$2"
  mkdir -p "$ROOT/channels/$channel/linux-64" "$ROOT/channels/$channel/noarch"
  local subdir
  for subdir in linux-64 noarch; do
    compgen -G "$BUILD_ROOT/$output/$subdir/*.conda" >/dev/null || continue
    cp "$BUILD_ROOT/$output/$subdir/"*.conda "$ROOT/channels/$channel/$subdir/" || return
    # The sidecars travel beside the archives: a later recipe's fingerprint
    # looks its dependencies up in them.
    compgen -G "$BUILD_ROOT/$output/$subdir/*.fingerprint.json" >/dev/null || continue
    cp "$BUILD_ROOT/$output/$subdir/"*.fingerprint.json "$ROOT/channels/$channel/$subdir/"
  done
  rattler-index fs "$ROOT/channels/$channel" --target-platform linux-64 >/dev/null &&
    rattler-index fs "$ROOT/channels/$channel" --target-platform noarch >/dev/null
}

recipe_variant() {
  local recipe="$1" stage_variant="$2"
  case "$recipe" in
    devkit-finalize-elf | patchelf | sysroot | llvm-libgcc | libcxx | clang | make | libxcrypt | perl | pkgconf | openssl | ninja | cmake | libuv | rhash | c-ares | keyutils | libev | libedit | bzip2 | zlib | zstd | ncurses | libiconv | liblzma | icu | gettext | krb5 | libssh2 | libnghttp2 | curl | expat | lzo | lz4-c | libarchive | jsoncpp | cppdap | libpsl | libxml2)
      printf '%s\n' "$stage_variant"
      ;;
    *)
      printf '\n'
      ;;
  esac
}

run_stage() {
  local stage_variant="$1" channel="$2" input_channel="$3"
  local RUN_UPSTREAM_TESTS=0
  [[ "$channel" != result-rebuild ]] || RUN_UPSTREAM_TESTS=1
  printf 'Bootstrap stage %s: upstream/package tests %s\n' \
    "$channel" "$RUN_UPSTREAM_TESTS"
  local manifest="$ROOT/channels/$channel/stage-packages.txt"
  mkdir -p "${manifest%/*}"

  # A fresh state replaces any stale one, so a stage that starts from scratch
  # never skips a recipe. --resume reuses the state after checking that it
  # belongs to this stage, commit and plan and that its archives are intact.
  local work="$STAGE_STATE_DIR/$channel"
  local -a state_args=(--resume)
  ((RESUME)) || state_args=()
  stage_state init --work "$work" --stage "$MODE" --channel "$channel" \
    --channel-dir "$ROOT/channels/$channel" "${state_args[@]}" \
    -- "${BOOTSTRAP_RECIPES[@]}"

  local recipe variant output
  for recipe in "${BOOTSTRAP_RECIPES[@]}"; do
    if [[ "$(stage_state show --work "$work" "$recipe")" == done ]]; then
      printf 'Skip %s: published earlier in this stage\n' "$recipe"
      continue
    fi
    if [[ -n "$DEADLINE" ]]; then
      # A recipe that has started is never interrupted: the timeout would kill
      # the job before it can upload. The deadline check uses a per-stage
      # estimate with a margin, see bootstrap-estimates.json.
      local estimate report
      estimate="$(stage_state estimate --estimates "$ESTIMATES" \
        --stage "$MODE" -- "$recipe")"
      if (( $(date +%s) + estimate > DEADLINE )); then
        report="$(stage_state summary --work "$work")"
        printf 'Stage %s incomplete: %s would not finish before the deadline.\n%s\n' \
          "$MODE" "$recipe" "$report"
        [[ -z "${GITHUB_STEP_SUMMARY:-}" ]] || printf '%s\n' "$report" >>"$GITHUB_STEP_SUMMARY"
        exit 75
      fi
    fi
    variant="$(recipe_variant "$recipe" "$stage_variant")"
    output="$recipe"
    stage_state start --work "$work" "$recipe"
    # The call below runs under "if !", which disables errexit inside the
    # function, so its steps are chained explicitly to reach the handler.
    if ! build_and_publish "$recipe" "$variant" "$output" "$channel" \
      "$stage_variant" "$input_channel"; then
      stage_state fail --work "$work" "$recipe"
      printf 'error: bootstrap recipe failed in stage %s: %s\n' "$MODE" "$recipe" >&2
      exit 1
    fi
    stage_state done --work "$work" "$recipe" --output-dir "$BUILD_ROOT/$output"
  done
  # Derived from the state so that it is complete after a resume as well.
  stage_state manifest --work "$work" >"$manifest"
  if [[ "$channel" == result-rebuild ]]; then
    bash "$ROOT/scripts/check-result.sh" --closure-only "$ROOT/channels/$channel"
  else
    bash "$ROOT/scripts/check-result.sh" "$ROOT/channels/$channel"
  fi
  local report
  report="$(stage_state summary --work "$work")"
  printf 'Stage durations (state: %s)\n%s\n' "$work/state.json" "$report"
  [[ -z "${GITHUB_STEP_SUMMARY:-}" ]] || printf '%s\n' "$report" >>"$GITHUB_STEP_SUMMARY"
}

stage_state() {
  python3 "$ROOT/scripts/stage-state.py" "$@"
}

build_and_publish() {
  local recipe="$1" variant="$2" output="$3" channel="$4" stage_variant="$5" input_channel="$6"
  local input_channel_dir=""
  if [[ "$stage_variant" == dirty ]]; then
    build "$recipe" "$variant" "$output" dirty \
      --channel "$ROOT/channels/dirty" --channel "$ROOT/channels/seed"
  else
    input_channel_dir="$ROOT/channels/$input_channel"
    build "$recipe" "$variant" "$output" "$channel" \
      --channel "$input_channel_dir"
  fi &&
    publish "$output" "$channel"
}

prepare_output() {
  local channel="$1" input="$2"
  # Validate the input before clearing this stage's output. Never clear siblings.
  local -a archives
  mapfile -t archives < <(compgen -G "$ROOT/channels/$input/noarch/tzdata-*.conda" || true)
  ((${#archives[@]} == 1)) || {
    echo 'error: input channel must contain exactly one tzdata archive' >&2
    exit 1
  }
  rm -rf -- "$ROOT/channels/$channel"
  mkdir -p "$ROOT/channels/$channel/linux-64" "$ROOT/channels/$channel/noarch" "$BUILD_ROOT"
  cp "${archives[0]}" "$ROOT/channels/$channel/noarch/"
  rattler-index fs "$ROOT/channels/$channel" --target-platform linux-64 >/dev/null
  rattler-index fs "$ROOT/channels/$channel" --target-platform noarch >/dev/null
}

verify_input() {
  python3 "$ROOT/scripts/channel-artifact.py" verify --plan "$PLAN_FILE" \
    --stage "$1" --channel "$ROOT/channels/$2"
}

seal_output() {
  local stage="$1" channel="$2"
  shift 2
  python3 "$ROOT/scripts/channel-artifact.py" seal --plan "$PLAN_FILE" \
    --stage "$stage" --channel "$ROOT/channels/$channel" "$@"
}

read_bootstrap_order
case "$MODE" in
  dirty)
    "$ROOT/scripts/fetch-seed.sh"
    "$ROOT/scripts/check-seed.sh"
    # On resume the published channel is the record of finished recipes and
    # must survive; the state check in run_stage rejects any other channel.
    ((RESUME)) || prepare_output dirty seed
    # Dirty still prefers its own published packages, falling back to seed.
    run_stage dirty dirty seed
    seal_output dirty dirty
    ;;
  result)
    verify_input dirty dirty
    ((RESUME)) || prepare_output result dirty
    run_stage result result dirty
    seal_output result result --input dirty "$ROOT/channels/dirty"
    ;;
  selfhost)
    verify_input result result
    ((RESUME)) || prepare_output result-rebuild result
    # Input result is immutable; upstream tests run during this build only.
    run_stage result result-rebuild result
    seal_output selfhost result-rebuild --input result "$ROOT/channels/result"
    ;;
  test)
    verify_input selfhost result-rebuild
    bash "$ROOT/scripts/test-bootstrap-stage.sh" "$ROOT/channels/result-rebuild" \
      "$ROOT/channels/result-rebuild/stage-packages.txt"
    bash "$ROOT/scripts/check-result.sh" "$ROOT/channels/result-rebuild"
    # Tests must not mutate the channel handed off to ordinary builds.
    verify_input selfhost result-rebuild
    ;;
esac
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  printf 'Bootstrap stage %s completed.\n' "$MODE" >>"$GITHUB_STEP_SUMMARY"
fi
