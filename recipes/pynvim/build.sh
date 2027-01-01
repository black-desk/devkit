#!/usr/bin/env bash
set -euxo pipefail

source "${BUILD_PREFIX}/lib/devkit/share/devkit/install-env.sh"
devkit_start_install

source "${BUILD_PREFIX}/lib/devkit/share/devkit/clang-env.sh"


export UV_NO_CONFIG=1 UV_OFFLINE=1 UV_PYTHON_DOWNLOADS=never
export UV_CACHE_DIR="${SRC_DIR}/.uv-cache"
export UV_TOOL_DIR="${DEVKIT_INSTALL_PREFIX}/lib/devkit/share/devkit/python-tools"
export UV_TOOL_BIN_DIR="${DEVKIT_INSTALL_PREFIX}/bin"
uv venv --python "${PREFIX}/bin/python" "${SRC_DIR}/build-venv"
uv pip install --python "${SRC_DIR}/build-venv/bin/python" \
	--no-index --find-links "${SRC_DIR}/artifacts" \
	--constraints "${RECIPE_DIR}/requirements.lock" setuptools
# Build the pinned greenlet and msgpack native extensions for the channel
# interpreter before uv installs the tool from the local wheel directory.
for source in greenlet-3.5.6 msgpack-1.2.3; do
	uv build --wheel --no-build-isolation \
		--python "${SRC_DIR}/build-venv/bin/python" \
		--out-dir "${SRC_DIR}/artifacts" "${SRC_DIR}/artifacts/${source}.tar.gz"
done
uv tool install --python "${PREFIX}/bin/python" --link-mode copy \
	--no-index --find-links "${SRC_DIR}/artifacts" --no-build \
	--constraints "${RECIPE_DIR}/requirements.lock" "pynvim==${PKG_VERSION}"
ln -sfn ../lib/devkit/share/devkit/python-tools/pynvim/bin/pynvim-python "${DEVKIT_INSTALL_PREFIX}/bin/pynvim-python"
rm -f "${UV_TOOL_DIR}/.lock" "${UV_TOOL_DIR}/.gitignore"

# Setuptools wheels contain extensions at different depths. Set their relative
# RUNPATH after uv lays out the wheels.
"${BUILD_PREFIX}/bin/python" - <<'PYTHON'
import os
from pathlib import Path
import subprocess

prefix = Path(os.environ['DEVKIT_INSTALL_PREFIX'])
tool = prefix / 'lib/devkit/share/devkit/python-tools/pynvim'
for extension in tool.rglob('*.so'):
    if extension.parent.name == 'msgpack' or extension.name.startswith('_test_extension.'):
        # These C extensions use only the host runtime.
        continue
    relative = os.path.relpath(prefix / 'lib/devkit/lib', extension.parent)
    subprocess.run(['patchelf', '--set-rpath', '$ORIGIN/' + relative, str(extension)], check=True)
PYTHON

mkdir -p "${SRC_DIR}/licenses"
for metadata in "${UV_TOOL_DIR}/pynvim/lib/python3.14/site-packages/"*.dist-info; do
	destination="${SRC_DIR}/licenses/$(basename "$metadata")"
	mkdir -p "$destination"
	(
		cd "$metadata"
		find . -type f \( -iname '*license*' -o -iname '*copying*' -o -iname '*notice*' \) \
			-exec cp --parents '{}' "$destination" \;
	)
done

# rattler-build compiles unpackaged .py files on a temporary copy with the
# current time and a random path in the bytecode. Compile the tree here with
# checked hash invalidation so packaging finds every .pyc and adds none.
"${PREFIX}/bin/devkit-normalize-python-install" \
  --python "${PREFIX}/bin/python" --installed-prefix "${PREFIX}" "${DEVKIT_INSTALL_PREFIX}"
devkit_finish_install
