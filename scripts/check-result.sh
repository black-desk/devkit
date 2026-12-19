#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH LD_PRELOAD
ROOT="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
CLOSURE_ONLY=0
if [[ "${1:-}" == --closure-only ]]; then
  CLOSURE_ONLY=1
  shift
fi
CHANNEL="$(cd -- "${1:-$ROOT/channels/result}" && pwd)"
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
CONDA_PKGS_DIRS="$tmp/pkgs" mamba create --prefix "$tmp/prefix" --dry-run --json --offline --override-channels --channel "file://$CHANNEL" --strict-channel-priority --platform linux-64 sysroot_linux-64 clang-minimal cmake-minimal llvm-libgcc libcxx make pkgconf ninja zlib gnuconfig perl libxcrypt >"$tmp/result.json"
jq -e '.success == true' "$tmp/result.json" >/dev/null || {
  echo 'error: stage-only solve failed' >&2
  exit 1
}
# The bootstrap closure: the build tools under libexec, the runtime they
# need, and the tools every recipe drives them with.
expected_names=$'clang-minimal\ncmake-minimal\ngnuconfig\nlibcxx\nlibxcrypt\nllvm-libgcc\nmake\nninja\nperl\npkgconf\nsysroot_linux-64\ntzdata\nzlib'
# Compare package sets with stable collation across developer/CI locales.
expected_names="$(printf '%s\n' "$expected_names" | LC_ALL=C sort -u)"
actual_names="$(jq -r '.actions.LINK[].name' "$tmp/result.json" | LC_ALL=C sort -u)"
[[ "$actual_names" == "$expected_names" ]] || {
  echo "error: expected package set [$expected_names], got [$actual_names]" >&2
  exit 1
}
while IFS=$'\t' read -r name channel_url; do
  channel_url="${channel_url%/}"
  [[ "$channel_url" == "file://$CHANNEL" ]] || {
    echo "error: $name came from outside stage channel: $channel_url" >&2
    exit 1
  }
done < <(jq -r '.actions.LINK[] | [.name, (.channel // .url // "")] | @tsv' "$tmp/result.json")
echo "stage-only tool interface solve: OK ($(jq '.actions.LINK | length' "$tmp/result.json") packages)"
((CLOSURE_ONLY == 0)) || exit 0

# Solver closure alone does not prove the installed compiler/runtime policy.
# The compiler of the closure is clang-minimal under libexec; the published
# clang is an ordinary package that this channel does not contain.
CONDA_PKGS_DIRS="$tmp/pkgs" mamba create --yes --prefix "$tmp/prefix" \
  --offline --override-channels --channel "file://$CHANNEL" \
  --strict-channel-priority --platform linux-64 \
  sysroot_linux-64 clang-minimal cmake-minimal llvm-libgcc libcxx make pkgconf \
  ninja zlib perl libxcrypt
export DEVKIT_CC_DIR="$tmp/prefix/lib/devkit/libexec/clang-minimal/bin"
export DEVKIT_CLANG_CFG="$tmp/prefix/lib/devkit/libexec/clang-minimal/share/devkit/clang.cfg"
bash "$ROOT/scripts/check-clang-policy.sh" "$tmp/prefix"
bash "$ROOT/scripts/check-clang-channel.sh" "$tmp/prefix"
python3 "$ROOT/scripts/check-glibc-baseline.py" "$tmp/prefix"
layout_args=()
[[ "${CHANNEL##*/}" != dirty ]] || layout_args+=(--allow-seed-runtime-aliases)
python3 "$ROOT/scripts/check-development-layout.py" "$tmp/prefix" "${layout_args[@]}"
export PATH="$tmp/prefix/lib/devkit/libexec/cmake-minimal/bin:${DEVKIT_CC_DIR}:$tmp/prefix/bin:${PATH}"
# cmake-minimal installs under libexec; ninja, make and pkgconf install into bin.
for executable in cmake ninja make pkgconf; do
  "$(command -v "$executable")" --version
done
"$tmp/prefix/bin/perl" -MStorable -e 'print "perl runtime: OK\n"'
test "$(command -v cmake)" = "$tmp/prefix/lib/devkit/libexec/cmake-minimal/bin/cmake"
