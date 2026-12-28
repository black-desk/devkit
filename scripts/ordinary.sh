#!/usr/bin/env bash
set -euo pipefail

# Build the ordinary recipes the plan selected, in dependency levels, then
# seal the channel and test the installed packages.
#
# A level takes an archive instead of building it when the planned inputs
# match a published archive (scripts/dependency-graph/dependency_graph/
# fingerprints.py). What it builds is compared with the published archive:
# a bumped package must differ, an unbumped one must be equal. An unbumped
# package that differs stays in the channel for this run, so that its
# consumers can be verified too, and fails the level at its end.

ROOT="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
DEVKIT_CHANNEL="${DEVKIT_CHANNEL:-https://prefix.dev/black-desk}"
PLAN_FILE="${PLAN_FILE:-$ROOT/.build-output/affected-plan.json}"
# The published manifest, the sidecars of an earlier run of this branch and
# the place comparison downloads go; all optional.
DEVKIT_FINGERPRINTS="${DEVKIT_FINGERPRINTS:-}"
DEVKIT_ORDINARY_CACHE="${DEVKIT_ORDINARY_CACHE:-}"
CHANNEL="$ROOT/channels/ordinary"
MANIFEST="$CHANNEL/stage-packages.txt"
TAKEN="$CHANNEL/taken-packages.txt"
FAILURES="$CHANNEL/verify-failures.txt"
PACKAGE_MAP="$CHANNEL/recipe-packages.txt"
PUBLISHED="$ROOT/.build-output/published"
GRAPH="$ROOT/scripts/dependency-graph/graph"
usage() {
  echo 'usage: ordinary.sh level N | seal | reproduce RECIPE | test RECIPE...' >&2
  [[ $# == 0 ]] || echo "error: $1" >&2
  exit 2
}

MODE="${1:-}"
[[ -n "$MODE" ]] || usage "missing command"
shift

python3 "$ROOT/scripts/channel-artifact.py" validate-plan --plan "$PLAN_FILE"
BOOTSTRAP_REQUIRED="$(jq -r '.bootstrap_required' "$PLAN_FILE")"
PLANNING_BASE="$(jq -r '.planning_base // "git"' "$PLAN_FILE")"
if [[ "$(jq '(.ordinary_recipes + .retest_recipes) | length' "$PLAN_FILE")" == 0 ]]; then
  echo 'No ordinary recipes selected.' >&2
  exit 1
fi

dependency_channels() {
  [[ "$BOOTSTRAP_REQUIRED" != true ]] || printf '%s\n' "$ROOT/channels/closure"
  printf '%s\n' "$DEVKIT_CHANNEL"
}

channels() {
  printf '%s\n' "$CHANNEL"
  dependency_channels
}

index_channel() {
  mkdir -p "$CHANNEL/linux-64" "$CHANNEL/noarch"
  rattler-index fs "$CHANNEL" --target-platform linux-64 >/dev/null
  rattler-index fs "$CHANNEL" --target-platform noarch >/dev/null
}

verify_closure() {
  [[ "$BOOTSTRAP_REQUIRED" != true ]] || \
    python3 "$ROOT/scripts/channel-artifact.py" verify --plan "$PLAN_FILE" \
      --channel "$ROOT/channels/closure" --stage closure
}

# The plan's outputs of one recipe: name, version, build number and action.
plan_items() {
  # A plan from before the classification existed publishes all it selects.
  jq -c --arg recipe "recipes/$1" \
    '[.selected[] | select(.recipe == $recipe) |
      {name: .package, version, number: .build_number, build: .build_string,
       action: (.action // "publish")}]' "$PLAN_FILE"
}

fingerprint_tables() {
  local -a tables=()
  [[ -z "$DEVKIT_FINGERPRINTS" ]] || tables+=("$DEVKIT_FINGERPRINTS")
  tables+=("$CHANNEL")
  [[ "$BOOTSTRAP_REQUIRED" != true ]] || tables+=("$ROOT/channels/closure")
  printf '%s\n' "${tables[@]}"
}

variant_args() {
  case "$1" in
    patchelf | devkit-finalize-elf | sysroot | llvm-libgcc | libcxx | clang | make | perl | pkgconf | openssl | ninja | cmake | zlib | zstd | ncurses | libiconv | liblzma | icu | libxml2)
      printf -- '--variant-config\n%s\n' "$ROOT/variants/result.yaml"
      ;;
  esac
}

# Record an archive for testing. Candidates are checked against the published
# channel before they stay in the stage publication manifest.
record_archive() {
  local recipe="$1" subdir="$2" archive="$3" kind="$4"
  printf '%s\t%s/%s\n' "$recipe" "$subdir" "${archive##*/}" >>"$PACKAGE_MAP"
  if [[ "$kind" == candidate ]]; then
    printf '%s/%s\n' "$subdir" "${archive##*/}" >>"$MANIFEST"
  else
    printf '%s/%s\n' "$subdir" "${archive##*/}" >>"$TAKEN"
  fi
}

publish_recipe() {
  local recipe="$1"
  local output_dir="$ROOT/output/$recipe"
  local subdir archive archive_count=0
  for subdir in linux-64 noarch; do
    [[ -d "$output_dir/$subdir" ]] || continue
    while IFS= read -r -d '' archive; do
      cp "$archive" "$CHANNEL/$subdir/"
      [[ ! -f "$archive.fingerprint.json" ]] || cp "$archive.fingerprint.json" "$CHANNEL/$subdir/"
      record_archive "$recipe" "$subdir" "$CHANNEL/$subdir/${archive##*/}" candidate
      archive_count=$((archive_count + 1))
    done < <(
      find "$output_dir/$subdir" -maxdepth 1 -type f \
        \( -name '*.conda' -o -name '*.tar.bz2' \) -print0
    )
  done
  ((archive_count > 0)) || {
    printf 'error: no package archive found for recipes/%s\n' "$recipe" >&2
    return 1
  }
}

# Download the newest published archive of a version into the channel, for a
# recipe whose published archive is tested again instead of rebuilt. The plan
# names the build; a missing one is an error, since the channel and the plan
# disagree about what was published.
take_published() {
  local recipe="$1" item name version number subdir archive
  while IFS= read -r item; do
    name="$(jq -r .name <<<"$item")"
    version="$(jq -r .version <<<"$item")"
    number="$(jq -r .number <<<"$item")"
    archive="$(bash "$GRAPH" fingerprints fetch-published \
      --channel "$DEVKIT_CHANNEL" --name "$name" --version "$version" \
      --number "$number" --destination "$PUBLISHED/$name-$version-$number")" || {
      printf 'error: published archive of %s %s %s not found for recipes/%s\n' \
        "$name" "$version" "$number" "$recipe" >&2
      return 1
    }
    for subdir in linux-64 noarch; do
      [[ "$(basename "$(dirname "$archive")")" == "$subdir" ]] || continue
      cp "$archive" "$CHANNEL/$subdir/"
      record_archive "$recipe" "$subdir" "$CHANNEL/$subdir/${archive##*/}" taken
    done
  done < <(plan_items "$recipe" | jq -c '.[]')
}

# Compare a built recipe with the newest published archive of its version. A
# bump claims a change in the payload or in depends; an unbumped rebuild must
# be equal. The first build of a version has nothing to compare with.
compare_published() {
  local recipe="$1" item name version number build published_dir published archive report status
  while IFS= read -r item; do
    name="$(jq -r .name <<<"$item")"
    version="$(jq -r .version <<<"$item")"
    number="$(jq -r .number <<<"$item")"
    build="$(jq -r .build <<<"$item")"
    archive="$(awk -F '\t' -v r="$recipe" '$1 == r {print $2}' "$PACKAGE_MAP" |
      awk -F '/' -v filename="$name-$version-$build" '$2 == filename".conda" || $2 == filename".tar.bz2" {print; exit}')"
    [[ -n "$archive" ]] || {
      printf 'error: no archive for planned output %s %s %s\n' "$name" "$version" "$build" >&2
      return 1
    }
    subdir="${archive%%/*}"
    published_dir="$PUBLISHED/$name-$version"
    status=0
    if [[ "$PLANNING_BASE" == published-channel ]]; then
      report="$(bash "$GRAPH" fingerprints compare-published "$CHANNEL/$archive" \
        --table "$DEVKIT_FINGERPRINTS" --channel "$DEVKIT_CHANNEL" \
        --destination "$published_dir")" || status=$?
    elif published="$(bash "$GRAPH" fingerprints fetch-published --channel "$DEVKIT_CHANNEL" \
      --name "$name" --version "$version" --destination "$published_dir")"; then
      report="$(bash "$GRAPH" fingerprints compare "$CHANNEL/$archive" "$published")"
    else
      status=$?
    fi
    if ((status != 0)); then
      [[ "$status" == 3 ]] || return "$status"
      [[ "$(jq -r .action <<<"$item")" == publish ]] || {
        printf 'recipes/%s\t%s %s %s is not published; cannot verify that it is unchanged\n' \
          "$recipe" "$name" "$version" "$number" >>"$FAILURES"
      }
      continue
    fi
    if [[ "$(jq -r .action <<<"$item")" == publish ]]; then
      # A false comparison is the expected outcome for a valid bump.
      if jq -e .equal <<<"$report" >/dev/null; then
        printf 'recipes/%s\t%s %s %s is bumped but equal to the published archive\n' \
          "$recipe" "$name" "$version" "$number" >>"$FAILURES"
      fi
    elif jq -e .equal <<<"$report" >/dev/null; then
      # Equal to the published archive: it is that archive, so it is not
      # published again. It stays in the channel for its consumers.
      printf '%s/%s\n' "$subdir" "${archive##*/}" >>"$TAKEN"
      awk -v line="$subdir/${archive##*/}" '$0 != line' "$MANIFEST" >"$MANIFEST.tmp"
      mv "$MANIFEST.tmp" "$MANIFEST"
    else
      printf 'recipes/%s\t%s %s %s changed without a bump: %s\n' \
        "$recipe" "$name" "$version" "$number" \
        "$(jq -c '[.differences[].path] | unique | .[0:5]' <<<"$report")" >>"$FAILURES"
    fi
  done < <(plan_items "$recipe" | jq -c '.[]')
}

build_level() {
  local level="$1" count recipe decision
  count="$(jq '.ordinary_levels | length' "$PLAN_FILE")"
  [[ "$level" =~ ^[0-9]+$ ]] && ((level < count)) ||
    { echo "error: no ordinary level $level (plan has $count)" >&2; exit 1; }
  verify_closure
  index_channel
  touch "$MANIFEST" "$TAKEN" "$FAILURES"
  local -a channel_args=() tables=() sidecar_args=()
  mapfile -t tables < <(fingerprint_tables)
  for table in "${tables[@]}"; do sidecar_args+=(--fingerprint-table "$table"); done
  while IFS= read -r channel; do
    channel_args+=(--channel "$channel")
  done < <(channels)
  while IFS= read -r recipe; do
    local -a variant_args
    mapfile -t variant_args < <(variant_args "$recipe")
    # The take-or-build decision needs the solve the build will do; the
    # caches of this run and of earlier runs are among its tables.
    decision="$(bash "$GRAPH" fingerprints decide \
      --recipe-dir "$ROOT/recipes/$recipe" "${variant_args[@]}" "${channel_args[@]}" \
      --published-channel "$DEVKIT_CHANNEL" --destination "$CHANNEL" \
      ${DEVKIT_ORDINARY_CACHE:+--cache-dir "$DEVKIT_ORDINARY_CACHE"} \
      --tables "${tables[@]}" </dev/null)" || {
      echo "error: cannot plan recipes/$recipe against the channel" >&2
      exit 1
    }
    if [[ "$(jq -r .decision <<<"$decision")" == skip ]]; then
      while IFS= read -r archive; do
        record_archive "$recipe" "$(basename "$(dirname "$archive")")" "$archive" candidate
      done < <(jq -r '.archives[]' <<<"$decision")
      printf 'Taking recipes/%s (level %s): inputs match an existing archive\n' "$recipe" "$level"
    else
      printf 'Building recipes/%s (level %s): %s\n' "$recipe" "$level" "$(jq -r .reason <<<"$decision")"
      bash "$ROOT/scripts/build-package.sh" --recipe "$recipe" \
        --output-dir "$ROOT/output/$recipe" "${variant_args[@]}" "${sidecar_args[@]}" \
        -- "${channel_args[@]}"
      if [[ -n "${DEVKIT_CACHE_OUTPUT:-}" ]]; then
        python3 "$ROOT/scripts/package-build-cache.py" store "$ROOT/output/$recipe" \
          "$DEVKIT_CACHE_OUTPUT"
      fi
      publish_recipe "$recipe"
    fi
    compare_published "$recipe"
    index_channel
  done < <(jq -r ".ordinary_levels[$level][]" "$PLAN_FILE")
  if [[ -s "$FAILURES" ]]; then
    cat "$FAILURES" >&2
    echo "error: level $level built packages that fail verification; see $FAILURES" >&2
    exit 1
  fi
}

reproduce_recipe() {
  local recipe="$1"
  verify_closure
  python3 "$ROOT/scripts/channel-artifact.py" verify --plan "$PLAN_FILE" \
    --channel "$CHANNEL" --stage ordinary
  local -a options
  mapfile -t options < <(variant_args "$recipe")
  if [[ -n "$DEVKIT_FINGERPRINTS" ]]; then
    options+=(--table "$DEVKIT_FINGERPRINTS")
  fi
  if [[ "$BOOTSTRAP_REQUIRED" == true ]]; then
    options+=(--local-table "$ROOT/channels/closure")
  fi
  # The Python driver supplies the reconstructed ordinary overlay first.
  # Keep the same closure and published channel priority as the level build.
  local channel
  while IFS= read -r channel; do
    options+=(--channel-input "$channel")
  done < <(dependency_channels)
  [[ -z "$DEVKIT_ORDINARY_CACHE" ]] || options+=(--cache "$DEVKIT_ORDINARY_CACHE")
  [[ -z "${DEVKIT_CACHE_OUTPUT:-}" ]] || options+=(--save "$DEVKIT_CACHE_OUTPUT")
  python3 "$ROOT/scripts/package-build-cache.py" reproduce "$recipe" \
    --plan "$PLAN_FILE" --channel "$CHANNEL" --work "$ROOT/.build-output/reproduce/$recipe" \
    "${options[@]}"
}

seal_channel() {
  local recipe archive
  index_channel
  touch "$MANIFEST" "$TAKEN"
  awk '!seen[$0]++' "$MANIFEST" >"$MANIFEST.tmp"
  mv "$MANIFEST.tmp" "$MANIFEST"
  # Recipes a change reaches only through their tests are not rebuilt: the
  # published archive the plan names is placed in the channel and tested.
  while IFS= read -r recipe; do
    take_published "$recipe"
  done < <(jq -r '.retest_recipes[]' "$PLAN_FILE")
  index_channel
  while IFS= read -r archive; do
    [[ -f "$CHANNEL/$archive" ]] || {
      echo "error: manifest archive missing from channel: $archive" >&2
      exit 1
    }
  done < <(cat "$MANIFEST" "$TAKEN" 2>/dev/null)
  while IFS= read -r recipe; do
    grep -q "^${recipe}$(printf '\t')" "$PACKAGE_MAP" 2>/dev/null || {
      echo "error: no archive of recipes/$recipe reached the ordinary channel" >&2
      exit 1
    }
  done < <(jq -r '.ordinary_recipes[], .retest_recipes[]' "$PLAN_FILE")
  local -a input_args=()
  [[ "$BOOTSTRAP_REQUIRED" != true ]] || input_args=(--input closure "$ROOT/channels/closure")
  python3 "$ROOT/scripts/channel-artifact.py" seal --plan "$PLAN_FILE" \
    --channel "$CHANNEL" --stage ordinary "${input_args[@]}"
}

test_recipes() {
  (($#)) || usage "test needs at least one recipe"
  local recipe archive channel
  local -a channel_args=()
  index_channel
  while IFS= read -r channel; do
    channel_args+=(--channel "$channel")
  done < <(channels)
  for recipe in "$@"; do
    [[ -f "$PACKAGE_MAP" ]] && grep -q "^${recipe}$(printf '\t')" "$PACKAGE_MAP" || {
        echo "error: no archive recorded for recipe $recipe" >&2
        exit 1
      }
    while IFS=$'\t' read -r _ archive; do
      printf 'Testing packages of recipes/%s: %s\n' "$recipe" "$archive"
      env -u LD_LIBRARY_PATH -u LD_PRELOAD rattler-build test \
        --package-file "$CHANNEL/$archive" --no-config --channel-priority strict \
        "${channel_args[@]}"
    done < <(awk -F '\t' -v r="$recipe" '$1 == r' "$PACKAGE_MAP")
  done
}

case "$MODE" in
  level) (($# == 1)) || usage "level takes one number"; build_level "$1" ;;
  seal) (($# == 0)) || usage "seal takes no argument"; seal_channel ;;
  reproduce) (($# == 1)) || usage "reproduce takes one recipe"; reproduce_recipe "$1" ;;
  test) test_recipes "$@" ;;
  *) usage "unknown command: $MODE" ;;
esac
