#!/usr/bin/env bash
set -euxo pipefail

source "${PREFIX}/lib/devkit/share/devkit/install-env.sh"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
export BUILD_DIR="${work}" PREFIX="${work}/prefix"
export RATTLER_BUILD_PACKAGE_FILES="${work}/files"
mkdir -p "${PREFIX}/bin"
install -m 0755 "$(type -P sleep)" "${work}/original"
ln "${work}/original" "${PREFIX}/bin/tool"
touch "${PREFIX}/bin/dependency"

devkit_start_install
mkdir -p "${DEVKIT_INSTALL_PREFIX}/bin"
install -m 0755 "$(type -P true)" "${DEVKIT_INSTALL_PREFIX}/bin/tool"
ln -s tool "${DEVKIT_INSTALL_PREFIX}/bin/alias"
"${PREFIX}/bin/tool" 60 &
pid=$!
trap 'kill "${pid}" 2>/dev/null || true; rm -rf "${work}"' EXIT
# Wait for exec to finish before replacing the file.
for ((attempt = 0; attempt < 100; attempt++)); do
  [[ /proc/${pid}/exe -ef "${work}/original" ]] && break
  kill -0 "${pid}"
  sleep 0.01
done
test "/proc/${pid}/exe" -ef "${work}/original"
devkit_finish_install

kill -0 "${pid}"
cmp "${work}/original" "$(type -P sleep)"
test -L "${PREFIX}/bin/alias"
"${PREFIX}/bin/alias"
test -f "${PREFIX}/bin/dependency"
printf '%s\n' bin/alias bin/tool >"${work}/expected"
diff -u "${work}/expected" "${RATTLER_BUILD_PACKAGE_FILES}"
