#!/usr/bin/env bash
set -ex

${PREFIX}/lib/devkit/share/gnuconfig/config.guess >guessed-triplet
test -s guessed-triplet
test "$("${PREFIX}/lib/devkit/share/gnuconfig/config.sub" x86_64-pc-linux-gnu)" = x86_64-pc-linux-gnu
