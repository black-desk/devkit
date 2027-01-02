#!/usr/bin/env bash
set -euo pipefail

# Build two closure rounds and verify the result in a third round.
#
# The closure contains a cycle through build and host dependencies. Separate
# minimal variants leaked their compiler names into outputs such as curl-config
# and Perl's Config.pm. Rebuilding those outputs with the full tools put the
# same dependencies back in the cycle. Iterate the full toolchain and prune by
# input fingerprint instead. Each round follows bootstrap-order.json and makes
# each output available immediately to recipes later in the order. The final
# archives are compared with the published channel to select what to upload.
# Round three must reproduce the archive identities, payloads and dependencies
# of round two before the closure channel can be sealed.
#
# Each invocation runs one round. It exits 0 when the round converged, 75 when
# another round is needed, and 1 when the round limit is reached without
# convergence or when a verification failure remains. State stays local to
# the slot. Later slots replay the rounds using cached packages.

ROOT="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
DEVKIT_CHANNEL="${DEVKIT_CHANNEL:-https://prefix.dev/black-desk}"
PLAN_FILE="${PLAN_FILE:-$ROOT/.build-output/affected-plan.json}"
DEVKIT_FINGERPRINTS="${DEVKIT_FINGERPRINTS:-}"
DEVKIT_ORDINARY_CACHE="${DEVKIT_ORDINARY_CACHE:-}"
CHANNEL="$ROOT/channels/closure"
WORK="$ROOT/.build-output/stage-work/closure"
MANIFEST="$CHANNEL/stage-packages.txt"
FAILURES="$CHANNEL/verify-failures.txt"
PACKAGE_MAP="$CHANNEL/recipe-packages.txt"
GRAPH="$ROOT/scripts/dependency-graph/graph"
ESTIMATES="$ROOT/scripts/bootstrap-estimates.json"
BOOTSTRAP_ORDER="${BOOTSTRAP_ORDER:-$ROOT/bootstrap-order.json}"

usage() {
  echo 'usage: closure.sh [round|test] [--resume] [--deadline TIME] | closure.sh reproduce RECIPE' >&2
  [[ $# == 0 ]] || echo "error: $1" >&2
  exit 2
}

MODE=round
MODE_SET=0
RESUME=0
DEADLINE=''
RECIPE=''
while (($#)); do
  case "$1" in
    --resume) RESUME=1 ;;
    --deadline)
      (($# >= 2)) || usage "--deadline needs a time"
      DEADLINE="$(date -d "$2" +%s 2>/dev/null)" || usage "unparsable deadline: $2"
      shift
      ;;
    round | test)
      ((MODE_SET == 0)) || usage "mode given twice"
      MODE="$1"
      MODE_SET=1
      ;;
    reproduce)
      ((MODE_SET == 0 && $# == 2)) || usage "reproduce takes one recipe"
      MODE=reproduce
      MODE_SET=1
      RECIPE="$2"
      shift
      ;;
    *) usage "unknown argument: $1" ;;
  esac
  shift
done

for tool in rattler-build rattler-index python3 jq; do
  command -v "$tool" >/dev/null 2>&1 || {
    printf 'error: required tool not found: %s\n' "$tool" >&2
    exit 1
  }
done

python3 "$ROOT/scripts/channel-artifact.py" validate-plan --plan "$PLAN_FILE"
PLANNING_BASE="$(jq -r '.planning_base // "git"' "$PLAN_FILE")"
[[ "$(jq -r '.bootstrap_required' "$PLAN_FILE")" == true ]] || {
  echo 'error: plan does not request the closure' >&2
  exit 1
}

index_recipe_outputs() {
  local subdir archive indexed_sha archive_sha
  local -a index_args
  for subdir in linux-64 noarch; do
    index_args=()
    for archive in "$@"; do
      [[ "$archive" == "$subdir/"* ]] || continue
      index_args=(--target-platform "$subdir")
      # Incremental indexing keeps the old record when a later round writes
      # a different archive with the same filename.
      indexed_sha="$(jq -r --arg name "${archive##*/}" \
        '(.["packages.conda"][$name] // .packages[$name]) | select(. != null) | .sha256 // "unknown"' \
        "$CHANNEL/$subdir/repodata.json")"
      [[ -n "$indexed_sha" ]] || continue
      archive_sha="$(sha256sum <"$CHANNEL/$archive")"
      if [[ "$indexed_sha" != "${archive_sha%% *}" ]]; then
        index_args+=(--force)
        break
      fi
    done
    if ((${#index_args[@]} > 0)); then
      rattler-index fs "$CHANNEL" "${index_args[@]}" >/dev/null
    fi
  done
}

verify_channel() {
  python3 "$ROOT/scripts/channel-artifact.py" verify --plan "$PLAN_FILE" \
    --stage closure --channel "$CHANNEL"
}

# The variant that selects the channel toolchain, as the closure iteration picks it.
variant_args() {
  local recipe="$1"
  case "$recipe" in
    devkit-finalize-elf | patchelf | sysroot | llvm-libgcc | libcxx | clang | make | libxcrypt | perl | pkgconf | openssl | ninja | cmake | libuv | rhash | c-ares | keyutils | libev | libedit | bzip2 | zlib | zstd | ncurses | libiconv | liblzma | icu | gettext | krb5 | libssh2 | libnghttp2 | curl | expat | lzo | lz4-c | libarchive | jsoncpp | cppdap | libpsl | libxml2 | bash | coreutils | diffutils | findutils | gmp | go | grep | libacl | libattr | libcap | libselinux | libsepol | libsigsegv | pcre2 | python | readline | rustup | sed | uv | gawk | mpfr)
      printf -- '--variant-config\n%s\n' "$ROOT/variants.yaml"
      ;;
  esac
}

plan_action() {
  local recipe="$1" package="$2" action
  action="$(jq -r --arg recipe "recipes/$recipe" --arg package "$package" \
    '[.selected[] | select(.recipe == $recipe and .package == $package) | .action // "publish"] | .[0] // "verify"' \
    "$PLAN_FILE")"
  # A change that reaches the closure only through its tests still has to
  # rebuild to the same payload; the closure has no separate retest path.
  [[ "$action" == retest ]] && action=verify
  printf '%s\n' "$action"
}

compare_recipe() {
  local recipe="$1" archive name version number action published_dir published report status
  while IFS=$'\t' read -r r archive; do
    [[ "$r" == "$recipe" ]] || continue
    local sidecar="$CHANNEL/$archive.fingerprint.json"
    [[ -f "$sidecar" ]] || {
      echo "error: no fingerprint sidecar for $archive" >&2
      exit 1
    }
    name="$(jq -r .name "$sidecar")"
    version="$(jq -r .version "$sidecar")"
    number="$(jq -r .build_number "$sidecar")"
    action="$(plan_action "$recipe" "$name")"
    published_dir="$ROOT/.build-output/published/$name-$version"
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
      if [[ "$action" != publish ]]; then
        printf 'recipes/%s\t%s %s %s is not published; cannot verify that it is unchanged\n' \
          "$recipe" "$name" "$version" "$number" >>"$FAILURES"
      fi
      continue
    fi
    if [[ "$action" == publish ]]; then
      if jq -e .equal <<<"$report" >/dev/null; then
        printf 'recipes/%s\t%s %s %s is bumped but equal to the published archive\n' \
          "$recipe" "$name" "$version" "$number" >>"$FAILURES"
      fi
    elif jq -e .equal <<<"$report" >/dev/null; then
      # Equal to the published archive: it is that archive, so it is not
      # published again. It stays in the channel for its consumers.
      awk -v line="$archive" '$0 != line' "$MANIFEST" >"$MANIFEST.tmp"
      mv "$MANIFEST.tmp" "$MANIFEST"
    else
      printf 'recipes/%s\t%s %s %s changed without a bump: %s\n' \
        "$recipe" "$name" "$version" "$number" \
        "$(jq -c '[.differences[].path] | unique | .[0:5]' <<<"$report")" >>"$FAILURES"
    fi
  done < <(awk -F '\t' -v r="$recipe" '$1 == r {print $1 "\t" $2}' "$PACKAGE_MAP")
}

if [[ "$MODE" == reproduce ]]; then
  verify_channel
  mapfile -t options < <(variant_args "$RECIPE")
  [[ -z "$DEVKIT_FINGERPRINTS" ]] || options+=(--table "$DEVKIT_FINGERPRINTS")
  [[ -z "$DEVKIT_ORDINARY_CACHE" ]] || options+=(--cache "$DEVKIT_ORDINARY_CACHE")
  [[ -z "${DEVKIT_CACHE_OUTPUT:-}" ]] || options+=(--save "$DEVKIT_CACHE_OUTPUT")
  python3 "$ROOT/scripts/package-build-cache.py" reproduce "$RECIPE" --closure \
    --plan "$PLAN_FILE" --channel "$CHANNEL" --work "$ROOT/.build-output/reproduce/$RECIPE" \
    --channel-input "$DEVKIT_CHANNEL" "${options[@]}"
  exit 0
fi

if [[ "$MODE" == test ]]; then
  verify_channel
  # The converged channel may have taken every archive in its last round, so
  # the publication manifest can be empty; the smoke tests the whole channel.
  test_manifest="$(mktemp)"
  for subdir in linux-64 noarch; do
    [[ -d "$CHANNEL/$subdir" ]] || continue
    for archive in "$CHANNEL/$subdir"/*.conda; do
      [[ -e "$archive" ]] && printf '%s/%s\n' "$subdir" "${archive##*/}"
    done
  done >"$test_manifest"
  bash "$ROOT/scripts/test-closure-channel.sh" "$CHANNEL" "$test_manifest"
  rm -f "$test_manifest"
  bash "$ROOT/scripts/check-result.sh" "$CHANNEL"
  # Tests must not mutate the channel handed off to ordinary builds.
  verify_channel
  exit 0
fi

main() {
  mapfile -t RECIPES < <(jq -r '.[]' "$BOOTSTRAP_ORDER")
  local -a state_args=()
  if ((RESUME)); then
    state_args=(--resume)
  else
    rm -rf -- "$CHANNEL"
  fi
  python3 "$ROOT/scripts/closure-state.py" init --work "$WORK" \
    --channel-dir "$CHANNEL" "${state_args[@]}" \
    -- "${RECIPES[@]}"
  round="$(python3 "$ROOT/scripts/closure-state.py" round --work "$WORK")"

  mkdir -p "$CHANNEL/linux-64" "$CHANNEL/noarch"
  touch "$FAILURES" "$PACKAGE_MAP"
  # A checkpoint can be saved after an archive write and before indexing.
  local subdir
  for subdir in linux-64 noarch; do
    rattler-index fs "$CHANNEL" --target-platform "$subdir" --force >/dev/null
  done

  local -a channels_args=(--channel "$CHANNEL" --channel "$DEVKIT_CHANNEL")
  local -a tables=("$CHANNEL")
  [[ -z "$DEVKIT_FINGERPRINTS" || ! -f "$DEVKIT_FINGERPRINTS" ]] ||
    tables+=("$DEVKIT_FINGERPRINTS")
  local -a cache=()
  [[ -z "$DEVKIT_ORDINARY_CACHE" || ! -d "$DEVKIT_ORDINARY_CACHE" ]] ||
    cache+=(--cache-dir "$DEVKIT_ORDINARY_CACHE")
  local -a sidecar_args=()
  for table in "${tables[@]}"; do sidecar_args+=(--fingerprint-table "$table"); done

  printf 'Closure round %s\n' "$round"
  for recipe in "${RECIPES[@]}"; do
    if [[ "$(python3 "$ROOT/scripts/closure-state.py" show --work "$WORK" "$recipe")" == done ]]; then
      printf 'Skip %s: done earlier in this round\n' "$recipe"
      continue
    fi
    if [[ -n "$DEADLINE" ]]; then
      estimate="$(python3 "$ROOT/scripts/stage-state.py" estimate \
        --estimates "$ESTIMATES" --stage closure -- "$recipe")"
      if (( $(date +%s) + estimate > DEADLINE )); then
        printf 'Closure round %s incomplete: %s would not finish before the deadline.\n' \
          "$round" "$recipe"
        exit 75
      fi
    fi
    local -a variant=()
    mapfile -t variant < <(variant_args "$recipe")
    local -a decide_args=(
      fingerprints decide
      --recipe-dir "$ROOT/recipes/$recipe" "${variant[@]}" "${channels_args[@]}"
      --published-channel "$DEVKIT_CHANNEL" --destination "$CHANNEL"
      --tables "${tables[@]}"
    )
    ((${#cache[@]})) && decide_args+=("${cache[@]}")
    decision="$(bash "$GRAPH" "${decide_args[@]}")" || {
      echo "error: cannot plan recipes/$recipe against the channel" >&2
      exit 1
    }
    # Replace this recipe's previous record only when processing it. The map
    # stays in the work artifact for recipes already done in a resumed round.
    awk -F '\t' -v recipe="$recipe" '$1 != recipe' "$PACKAGE_MAP" >"$PACKAGE_MAP.tmp"
    mv "$PACKAGE_MAP.tmp" "$PACKAGE_MAP"
    if [[ "$(jq -r .decision <<<"$decision")" == skip ]]; then
      local -a taken=()
      while IFS= read -r archive; do
        local rel="${archive#"$CHANNEL"/}"
        printf '%s\t%s\n' "$recipe" "$rel" >>"$PACKAGE_MAP"
        taken+=("$rel")
      done < <(jq -r '.archives[]' <<<"$decision")
      index_recipe_outputs "${taken[@]}"
      local -a archive_args=()
      for rel in "${taken[@]}"; do archive_args+=(--archive "$rel"); done
      python3 "$ROOT/scripts/closure-state.py" done --work "$WORK" \
        --channel-dir "$CHANNEL" "${archive_args[@]}" "$recipe"
      printf 'Taking recipes/%s: inputs match an existing archive\n' "$recipe"
      continue
    fi
    printf 'Building recipes/%s: %s\n' "$recipe" "$(jq -r .reason <<<"$decision")"
    python3 "$ROOT/scripts/closure-state.py" start --work "$WORK" "$recipe"
    if ! bash "$ROOT/scripts/build-package.sh" --recipe "$recipe" \
      --output-dir "$ROOT/output/$recipe" "${variant[@]}" "${sidecar_args[@]}" \
      -- "${channels_args[@]}"; then
      python3 "$ROOT/scripts/closure-state.py" fail --work "$WORK" "$recipe"
      printf 'error: closure recipe failed: %s\n' "$recipe" >&2
      exit 1
    fi
    if [[ -n "${DEVKIT_CACHE_OUTPUT:-}" ]]; then
      python3 "$ROOT/scripts/package-build-cache.py" store "$ROOT/output/$recipe" \
        "$DEVKIT_CACHE_OUTPUT" "$DEVKIT_ORDINARY_CACHE"
    fi
    local -a built=()
    for subdir in linux-64 noarch; do
      [[ -d "$ROOT/output/$recipe/$subdir" ]] || continue
      while IFS= read -r -d '' archive; do
        cp "$archive" "$CHANNEL/$subdir/"
        [[ ! -f "$archive.fingerprint.json" ]] ||
          cp "$archive.fingerprint.json" "$CHANNEL/$subdir/"
        printf '%s\t%s/%s\n' "$recipe" "$subdir" "${archive##*/}" >>"$PACKAGE_MAP"
        built+=("$subdir/${archive##*/}")
      done < <(
        find "$ROOT/output/$recipe/$subdir" -maxdepth 1 -type f \
          \( -name '*.conda' -o -name '*.tar.bz2' \) -print0
      )
    done
    ((${#built[@]})) || {
      echo "error: no package archive found for recipes/$recipe" >&2
      exit 1
    }
    index_recipe_outputs "${built[@]}"
    local -a archive_args=()
    for rel in "${built[@]}"; do archive_args+=(--archive "$rel"); done
    python3 "$ROOT/scripts/closure-state.py" done --work "$WORK" \
      --channel-dir "$CHANNEL" "${archive_args[@]}" "$recipe"
  done

  signatures_file="$(mktemp)"
  python3 "$ROOT/scripts/closure-state.py" signatures --channel-dir "$CHANNEL" \
    >"$signatures_file"
  set +e
  round_result="$(python3 "$ROOT/scripts/closure-state.py" round-finish \
    --work "$WORK" --signatures "$signatures_file")"
  code=$?
  set -e
  rm -f "$signatures_file"
  printf 'Closure round %s: %s\n' "$round" "$round_result"

  if ((code == 75)); then
    exit 75
  fi
  if ((code != 0)); then
    echo 'error: closure round 3 differs from round 2' >&2
    exit "$code"
  fi
  # Classify the final round's archives against the published channel regardless
  # of when they were built. Recompute the lists on a rerun of this slot.
  cut -f2 "$PACKAGE_MAP" >"$MANIFEST"
  : >"$FAILURES"
  for recipe in "${RECIPES[@]}"; do compare_recipe "$recipe"; done
  if [[ -s "$FAILURES" ]]; then
    cat "$FAILURES" >&2
    echo "error: closure verification failures; see $FAILURES" >&2
    exit 1
  fi
  python3 "$ROOT/scripts/channel-artifact.py" seal --plan "$PLAN_FILE" \
    --stage closure --channel "$CHANNEL"
  echo "Closure converged in round $round."
}

main "$@"
