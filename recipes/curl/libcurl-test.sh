#!/usr/bin/env bash
set -ex

test -f "${PREFIX}/lib/devkit/lib/libcurl.so.4"
curl --version | grep -F HTTP2
