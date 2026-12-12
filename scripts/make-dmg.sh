#!/bin/bash
set -euo pipefail

bundle="${1:?Expected the signed Switchly.app path}"
output="${2:?Expected the destination .dmg path}"
layout="$(dirname "$0")/../Resources/InstallerLayout.dsstore"
brand="$(plutil -extract CFBundleDisplayName raw "$bundle/Contents/Info.plist")"
icon="$bundle/Contents/Resources/AppIcon.icns"
[[ "$(basename "$bundle")" == "$brand.app" && -f "$icon" && -f "$layout" ]]
codesign --verify --deep --strict "$bundle"

scratch="$(mktemp -d "$(dirname "$output")/.installer.XXXXXXXX")"
mount_path="$scratch/volume"
cleanup() {
    if [[ -d "$mount_path" && "$(stat -f %d "$mount_path")" != "$(stat -f %d "$scratch")" ]]; then
        hdiutil detach -quiet "$mount_path" || return 1
    fi
    rm -rf "$scratch"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

mkdir "$mount_path"
size_kib="$(du -A -sk "$bundle" | cut -f1)"
size_mib=$((size_kib / 1024 + 48))
hdiutil create -quiet -size "${size_mib}m" -fs HFS+ -volname "$brand" -layout SPUD "$scratch/writable.dmg"
hdiutil attach -quiet -readwrite -nobrowse -noautoopen -mountpoint "$mount_path" "$scratch/writable.dmg"
ditto "$bundle" "$mount_path/$brand.app"
ln -s /Applications "$mount_path/Applications"
cp "$layout" "$mount_path/.DS_Store"
cp "$icon" "$mount_path/.VolumeIcon.icns"
xcrun SetFile -a C "$mount_path"
hdiutil detach -quiet "$mount_path"

image="$scratch/$brand.dmg"
hdiutil convert -quiet "$scratch/writable.dmg" -format UDZO -imagekey zlib-level=9 -o "$image"
hdiutil verify -quiet "$image"
xcrun swift - "$icon" "$image" <<'SWIFT'
import AppKit
guard let icon = NSImage(contentsOfFile: CommandLine.arguments[1]),
      NSWorkspace.shared.setIcon(icon, forFile: CommandLine.arguments[2], options: []) else { exit(1) }
SWIFT
mv -f "$image" "$output"
echo "已生成 $output"
