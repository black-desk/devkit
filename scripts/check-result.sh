#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH LD_PRELOAD
ROOT="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
CHANNEL="$(cd -- "${1:-$ROOT/channels/closure}" && pwd)"
for tool in mamba jq; do command -v "$tool" >/dev/null || {
  echo "error: required tool not found: $tool" >&2
  exit 1
}; done
for subdir in linux-64 noarch; do [[ -f "$CHANNEL/$subdir/repodata.json" ]] || {
  echo "error: missing $subdir repodata" >&2
  exit 1
}; done
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
required=(
  sysroot_linux-64 clang llvm-libgcc libcxx make perl pkgconf openssl
  ca-certificates ninja cmake gnuconfig gettext gettext-tools krb5 libssh2
  libnghttp2 curl libcurl expat libexpat lzo lz4-c libarchive jsoncpp cppdap
  bzip2 libuv rhash c-ares keyutils libev libedit zlib libzlib zstd ncurses
  libiconv liblzma icu libpsl libxml2 libxml2-16 libxcrypt gawk
)
CONDA_PKGS_DIRS="$tmp/pkgs" mamba create --prefix "$tmp/prefix" --dry-run --json \
  --offline --override-channels --channel "file://$CHANNEL" \
  --strict-channel-priority --platform linux-64 "${required[@]}" >"$tmp/result.json"
jq -e '.success == true' "$tmp/result.json" >/dev/null || {
  echo 'error: closure-only solve failed' >&2
  exit 1
}
# Require the requested tools and check the provenance of their runtime
# dependencies below. The solver selects the transitive dependency set.
expected_names="$(printf '%s\n' "${required[@]}" | LC_ALL=C sort -u)"
actual_names="$(jq -r '.actions.LINK[].name' "$tmp/result.json" | LC_ALL=C sort -u)"
missing_names="$(LC_ALL=C comm -23 <(printf '%s\n' "$expected_names") <(printf '%s\n' "$actual_names"))"
[[ -z "$missing_names" ]] || {
  echo "error: closure-only solve omitted required packages [$missing_names]" >&2
  exit 1
}
while IFS=$'\t' read -r name channel_url; do
  channel_url="${channel_url%/}"
  [[ "$channel_url" == "file://$CHANNEL" ]] || {
    echo "error: $name came from outside stage channel: $channel_url" >&2
    exit 1
  }
done < <(jq -r '.actions.LINK[] | [.name, (.channel // .url // "")] | @tsv' "$tmp/result.json")
echo "closure-only tool interface solve: OK ($(jq '.actions.LINK | length' "$tmp/result.json") packages)"
# Solver closure alone does not prove the installed compiler/runtime policy.
CONDA_PKGS_DIRS="$tmp/pkgs" mamba create --yes --prefix "$tmp/prefix" \
  --offline --override-channels --channel "file://$CHANNEL" \
  --strict-channel-priority --platform linux-64 "${required[@]}"
bash "$ROOT/scripts/check-clang-policy.sh" "$tmp/prefix"
bash "$ROOT/scripts/check-clang-channel.sh" "$tmp/prefix"
python3 "$ROOT/scripts/check-glibc-baseline.py" "$tmp/prefix"
# The same audit the recipes run as a test, from the checkout; the prefix
# under audit holds the closure, whose Perl runs it.
"$tmp/prefix/bin/perl" "$ROOT/recipes/devkit-check-package/check-package.pl" "$tmp/prefix"
for executable in awk cmake ninja make perl pkgconf openssl; do
  case "$executable" in
    openssl) "$tmp/prefix/bin/openssl" version ;;
    perl) "$tmp/prefix/bin/perl" -MStorable -e 'print "perl runtime: OK\n"' ;;
    *) "$tmp/prefix/bin/$executable" --version ;;
  esac
done
