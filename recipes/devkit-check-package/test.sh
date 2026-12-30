#!/usr/bin/env bash
set -ex

# Audit the files owned by this package.
devkit-check-package "${PREFIX}" --package "${PKG_NAME}"
