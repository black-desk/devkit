#!/usr/bin/env bash
set -euxo pipefail
# luv consumes this compatibility layer as source. Preserve its c-api
# directory and let the consuming build compile the implementation.
mkdir -p "${PREFIX}/lib/devkit/include/lua-compat-5.3-0.13"
cp -R c-api "${PREFIX}/lib/devkit/include/lua-compat-5.3-0.13/"
