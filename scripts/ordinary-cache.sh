#!/usr/bin/env bash
set -euo pipefail
shopt -s nullglob

# A sidecar is written after a package is built and normalized. Keep it with
# its archive so the next build can verify both before taking the package.
archive_pairs() {
  local archive
  for archive in "$@"; do
    [[ -f "$archive" && -f "$archive.fingerprint.json" ]] || continue
    printf '%s\0' "$archive" "$archive.fingerprint.json"
  done
}

case "$1" in
  pack)
    output="$(realpath -m "$3")"
    cd "$2"
    mapfile -d '' -t files < <(
      archive_pairs ordinary/{linux-64,noarch}/*.{conda,tar.bz2}
    )
    ((${#files[@]})) || exit 3
    tar --create --gzip --file "$output" -- "${files[@]}"
    ;;
  fetch)
    run_id="$2"
    destination="$(realpath -m "$3")"
    scratch="$(mktemp -d)"
    trap 'rm -rf -- "$scratch"' EXIT
    # Every ordinary artifact contains the work of all preceding levels. Prefer
    # the sealed channel, then the highest level. At the same level, prefer
    # completed work, then the latest failed attempt.
    while read -r _ _ _ _ artifact; do
      rm -rf -- "$scratch"/*
      if ! gh run download "$run_id" --name "$artifact" --dir "$scratch" </dev/null; then
        continue
      fi
      if ! tar --extract --gzip --file "$scratch/$artifact.tar.gz" --directory "$scratch"; then
        continue
      fi
      [[ -d "$scratch/ordinary" ]] || continue
      cd "$scratch/ordinary"
      mapfile -d '' -t files < <(archive_pairs {linux-64,noarch}/*.{conda,tar.bz2})
      cd "$scratch"
      ((${#files[@]})) || continue
      mkdir -p "$destination"
      (cd ordinary && cp --parents -- "${files[@]}" "$destination")
      printf 'Ordinary cache from run %s: %s (%s archives)\n' \
        "$run_id" "$artifact" "$(( ${#files[@]} / 2 ))"
      exit 0
    done < <(
      awk -F- '
        $0 == "ordinary-channel" {print 1, 0, 0, 0, $0}
        /^ordinary-level-[0-9]+$/ {print 0, $3, 1, 0, $0}
        /^ordinary-cache-[0-9]+-[0-9]+$/ {print 0, $3, 0, $4, $0}
      ' | sort -k1,1nr -k2,2nr -k3,3nr -k4,4nr
    )
    exit 3
    ;;
esac
