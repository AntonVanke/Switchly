#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
root=$PWD
out=$root/../dist
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$out"
(cd web && npm ci --no-fund --no-audit && npm run build)
(cd relay && go mod download && go test ./...)
for arch in amd64 arm64; do
    case $arch in
        amd64) digest=5b8cb7faf8726a2028ad96a66e54e6e81e8f361bc6175e5d22bbd997cc5177fb ;;
        arm64) digest=5e377cff994fc9362a6fcf695c53f226cfca3a3ef85bd3a3687cf252d6310165 ;;
    esac
    src=caddy_2.11.9_linux_$arch.tar.gz
    if [[ -n ${CADDY_CACHE:-} && -f $CADDY_CACHE/$src ]]; then
        cp "$CADDY_CACHE/$src" "$tmp/$src"
    else
        curl -fsSL --retry 3 "https://github.com/caddyserver/caddy/releases/download/v2.11.9/$src" -o "$tmp/$src"
    fi
    [[ $(shasum -a 256 "$tmp/$src" | cut -d' ' -f1) = "$digest" ]]
    folder=Switchly-Remote-linux-$arch
    bundle=$tmp/$folder
    mkdir -p "$bundle"/{bin,web,licenses}
    tar -xzf "$tmp/$src" -C "$bundle/bin" caddy LICENSE
    mv "$bundle/bin/LICENSE" "$bundle/licenses/Caddy"
    cp ../LICENSE "$bundle/licenses/Switchly"
    cp -R web/dist "$bundle/web/"
    cp install.sh "$bundle/"
    chmod 755 "$bundle/install.sh" "$bundle/bin/caddy"
    (cd relay && CGO_ENABLED=0 GOOS=linux GOARCH=$arch go build -mod=readonly -trimpath -ldflags="-s -w" -o "$bundle/bin/switchly-relay" .)
    for mod in github.com/gorilla/websocket golang.org/x/time; do
        dir=$(cd relay && go list -m -f '{{.Dir}}' "$mod")
        cp "$dir/LICENSE" "$bundle/licenses/$(basename "$mod")"
    done
    (cd web && node --input-type=module <<'JS'
import { readFileSync, existsSync } from 'node:fs'
const modules=JSON.parse(readFileSync('package-lock.json')).packages
for(const [path,pkg] of Object.entries(modules)){
    if(!path||pkg.dev)continue
    const license=['LICENSE','LICENSE.md','LICENSE.txt','license','license.md','LICENSE-MIT','LICENSE-MIT.txt'].find(x=>existsSync(path+'/'+x))
    console.log(path.replace('node_modules/',''),pkg.version,pkg.license)
    if(license)console.log(readFileSync(path+'/'+license,'utf-8'))
}
JS
    ) > "$bundle/licenses/phone.txt"
    COPYFILE_DISABLE=1 tar --format=ustar -czf "$out/$folder.tar.gz" -C "$tmp" "$folder"
    shasum -a 256 "$out/$folder.tar.gz"
done
