#!/usr/bin/env bash
set -ex

test "$(grep -c '^-----BEGIN CERTIFICATE-----$' "${PREFIX}/lib/devkit/etc/ssl/certs/ca-certificates.crt")" = 121
test "$(sha256sum "${PREFIX}/lib/devkit/etc/ssl/certs/ca-certificates.crt" | cut -d' ' -f1)" = a41b5d356aea97a529fe27e0f7316d2f9d946d75927476cf9cf1b90637d00505
