#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
root="$(cd ../.. && pwd)"
work="$root/.build/s3-pack"
mkdir -p "$work" "$root/dist"
tmp=$(mktemp -d "$work/compile.XXXXXXXX")
trap 'node -e "require(\"node:fs\").rmSync(process.argv[1], {recursive:true})" "$tmp"' EXIT
cp -R package.json package-lock.json quickapp.config.js src tools/verify-rpk.mjs "$tmp/"
(
  cd "$tmp"
  npm ci --ignore-scripts --no-audit --no-fund
  SWITCHLY_SIGN_RPK=1 npm run release
)
set -- "$tmp"/dist/*.release.*.rpk
export PATH="${ANDROID_HOME:-$root/.build/android-tools/sdk}/build-tools/36.0.0:$PATH"
node "$tmp/verify-rpk.mjs" "$1" "$root/dist/Switchly.apk"
mv "$1" "$root/dist/Switchly-S3.rpk"
shasum -a 256 "$root/dist/Switchly-S3.rpk"
