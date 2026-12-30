#!/usr/bin/env bash
set -ex

patchelf --version
# The binary's own RUNPATH is the relocatable one the audit requires.
test "$(patchelf --print-rpath "${PREFIX}/bin/patchelf")" = '$ORIGIN:$ORIGIN/../lib/devkit/lib'
