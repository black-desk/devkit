#!/usr/bin/env bash
set -ex

test -f "${PREFIX}/lib/devkit/lib/libexpat.so.1"
xmlwf -v | grep -F expat_2.8.5
