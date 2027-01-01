#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
umask 022
base=/opt/switchly-remote
public=$base/current/public
updates=$base/updates
[[ $EUID == 0 && -d "$public" && -f release.txt ]] || { echo '请在中继服务器上解压更新包，以 root 运行。' >&2; exit 1; }
exec 9>/run/switchly-remote-install.lock
flock -n 9 || { echo '已有更新正在进行。' >&2; exit 1; }
case "${1:-publish}" in
    publish|--stage) ;;
    *) echo 'Usage: ./publish-updates.sh [--stage]' >&2; exit 2;;
esac
[[ -z "${2:-}" && ! -L "$updates" ]]
if [[ -L "$public/updates" || -e "$public/updates" ]]; then
    [[ -L "$public/updates" && "$(readlink "$public/updates")" == "$updates" ]] || exit 1
fi
tmp=$(mktemp -d "$base/.updates.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
head -n 3 release.txt > "$tmp/manifest"
sed -n '4p' release.txt | base64 -d > "$tmp/signature"
openssl x509 -inform der -in UpdateSigner.cer -pubkey -noout > "$tmp/verify.pem"
openssl dgst -sha256 -verify "$tmp/verify.pem" -signature "$tmp/signature" "$tmp/manifest"
read -r app format version < release.txt
[[ "$app" == Switchly && "$format" == 1 && "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $(wc -l < release.txt) == 4 ]]
mkdir "$tmp/files"
for name in Switchly.dmg Switchly.apk; do
    read -r size hash < <(awk -v file="$name" '$1 == file { print $2, $3 }' "$tmp/manifest")
    [[ "$size" == "$(stat -c %s "$name")" && "$hash" == "$(sha256sum "$name" | cut -d' ' -f1)" ]]
    install -m 0644 "$name" "$tmp/files/$name"
done
install -m 0644 release.txt "$tmp/files/"
files=(release.txt Switchly.apk Switchly.dmg)
if [[ -e watch.txt || -e Switchly-Watch.apk ]]; then
    [[ "$(head -n 1 watch.txt)" == "Switchly-Watch 1 $version" && $(wc -l < watch.txt) == 3 ]]
    head -n 2 watch.txt > "$tmp/watch-manifest"
    sed -n '3p' watch.txt | base64 -d > "$tmp/watch-signature"
    openssl dgst -sha256 -verify "$tmp/verify.pem" -signature "$tmp/watch-signature" "$tmp/watch-manifest"
    read -r name size hash < <(sed -n '2p' watch.txt)
    [[ "$name" == Switchly-Watch.apk && "$size" == "$(stat -c %s "$name")" && "$hash" == "$(sha256sum "$name" | cut -d' ' -f1)" ]]
    install -m 0644 watch.txt "$name" "$tmp/files/"
    files+=(watch.txt Switchly-Watch.apk)
fi
install -d -m 0755 "$updates"
target="$updates/v$version"
if [[ -e "$target" ]]; then
    for name in "${files[@]}"; do cmp "$tmp/files/$name" "$target/$name"; done
else
    mv -T "$tmp/files" "$target"
fi
if [[ ! -L "$public/updates" ]]; then ln -s "$updates" "$public/updates"; fi
if [[ ${1:-publish} == --stage ]]; then echo "已校验 v$version，尚未切换最新版"; exit; fi
if [[ -s "$updates/latest.txt" ]]; then
    old=$(awk 'NR==1 {print $3}' "$updates/latest.txt")
    [[ "$(printf '%s\n%s\n' "$old" "$version" | sort -V | tail -1)" == "$version" ]] || exit 1
fi
install -m 0644 release.txt "$tmp/latest.txt"
mv -Tf "$tmp/latest.txt" "$updates/latest.txt"
echo "已发布 v$version"
