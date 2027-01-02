#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
root="$(cd ../.. && pwd)"
if [[ ${1:-} == --stage ]]; then
  tmp="$2"
  mkdir "$tmp"
else
  work="$root/.build/s3-pack"
  mkdir -p "$work" "$root/dist"
  tmp=$(mktemp -d "$work/compile.XXXXXXXX")
  trap 'rm -rf "$tmp"' EXIT
fi
cp -R package.json package-lock.json quickapp.config.js src tools/verify-rpk.mjs "$tmp/"
(
  cd "$tmp"
  npm ci --ignore-scripts --no-audit --no-fund
  SWITCHLY_SIGN_RPK=1 npm run release
)
mv "$tmp"/dist/*.release.*.rpk "$tmp/Switchly-S3.rpk"
if [[ ${1:-} != --stage ]]; then
  node "$tmp/verify-rpk.mjs" "$tmp/Switchly-S3.rpk"
  mv "$tmp/Switchly-S3.rpk" "$root/dist/"
  shasum -a 256 "$root/dist/Switchly-S3.rpk"
fi
