#!/bin/bash
set +x
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/signing.sh
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
build=$(plutil -extract CFBundleVersion raw Resources/Info.plist)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && -s "$archive" && -s "$passfile" ]] || exit 1
stage=$(mktemp -d "${TMPDIR:-/tmp}/switchly-mirror.XXXXXXXX")
trap 'if [[ -d "$stage/mount/Switchly.app" ]]; then hdiutil detach -quiet "$stage/mount"; fi; rm -rf "$stage"' EXIT
mkdir "$stage/payload" "$stage/mount"
cp dist/Switchly.{apk,dmg} "$stage/payload/"
hdiutil attach -readonly -nobrowse -noautoopen -quiet -mountpoint "$stage/mount" "$stage/payload/Switchly.dmg"
app="$stage/mount/Switchly.app"
codesign --verify --strict --deep "$app"
codesign -d --extract-certificates="$stage/signer" "$app" 2>/dev/null
cmp "$stage/signer0" Resources/UpdateSigner.cer
cmp "$app/Contents/Resources/UpdateSigner.cer" Resources/UpdateSigner.cer
[[ "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" == "$version" ]]
[[ "$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" == "$build" ]]
hdiutil detach -quiet "$stage/mount"
apk="$stage/payload/Switchly.apk"
apksigner verify "$apk"
package=$(aapt2 dump badging "$apk" | sed -n '1p')
[[ "$package" == "package: name='com.antonvanke.switchly' versionCode='$build' versionName='$version'"* ]]
unzip -p "$apk" assets/UpdateSigner.cer | cmp - Resources/UpdateSigner.cer

# Each client verifies the exact bytes of the first three lines before using the version or digest.
manifest="$stage/payload/release.txt"
printf 'Switchly 1 %s\n' "$version" > "$manifest"
for file in Switchly.dmg Switchly.apk; do
    size=$(stat -f %z "$stage/payload/$file")
    (( size > 0 && size <= 128 * 1024 * 1024 ))
    sha=$(shasum -a 256 "$stage/payload/$file" | cut -d' ' -f1)
    printf '%s %s %s\n' "$file" "$size" "$sha" >> "$manifest"
done
/usr/bin/openssl pkcs12 -in "$archive" -passin "file:$passfile" -nocerts -nodes |
    /usr/bin/openssl dgst -sha256 -sign /dev/stdin -out "$stage/signature" "$manifest"
/usr/bin/openssl x509 -inform der -in Resources/UpdateSigner.cer -pubkey -noout > "$stage/verify.pem"
/usr/bin/openssl dgst -sha256 -verify "$stage/verify.pem" -signature "$stage/signature" "$manifest"
/usr/bin/openssl base64 -A -in "$stage/signature" >> "$manifest"
printf '\n' >> "$manifest"
cp Resources/UpdateSigner.cer Remote/publish-updates.sh "$stage/payload/"
COPYFILE_DISABLE=1 tar --format=ustar -czf "$stage/updates.tar.gz" -C "$stage/payload" \
    Switchly.apk Switchly.dmg release.txt UpdateSigner.cer publish-updates.sh
mv -f "$stage/updates.tar.gz" "dist/Switchly-Updates.tar.gz"
echo "Switchly $version ($build) · dist/Switchly-Updates.tar.gz"
