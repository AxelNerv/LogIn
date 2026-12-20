#!/usr/bin/env bash
# Inspect the locally built backend IPK. Both formats use build.sh's backend root.
set -euo pipefail
ipk=$1 version=$2 commit=$3 repo=$4
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
tar -xzf "$ipk" -C "$stage"
tar -xzf "$stage/control.tar.gz" -C "$stage"
tar -xzf "$stage/data.tar.gz" -C "$stage"
grep -Fxq "URL: https://github.com/$repo" "$stage/control"
grep -Fxq '/etc/config/loghorizon' "$stage/conffiles"
test -x "$stage/usr/bin/loghorizon-safe"
test -f "$stage/usr/lib/loghorizon/service/safe.uc"
constants="$stage/usr/lib/loghorizon/core/constants.uc"
grep -Fq "\"$repo\"" "$constants"
grep -Fq "\"$commit\"" "$constants"
grep -Fq "c.LOGHORIZON_VERSION = env(\"LOGHORIZON_VERSION\", \"$version\");" "$constants"
