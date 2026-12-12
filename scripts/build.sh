#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_root"
if [[ "$#" -gt 1 || ( "$#" -eq 1 && "$1" != "--build-only" ) ]]; then
    echo "Usage: scripts/build.sh [--build-only]" >&2
    exit 2
fi
architecture="$(uname -m)"
signing_identity="${SWITCHLY_SIGN_IDENTITY:--}"
build_store="$project_root/.build/Switchly.noindex"
mkdir -p dist "$build_store"
build_dir="$(mktemp -d "$build_store/build.XXXXXXXX")"
trap 'rm -rf "$build_dir"' EXIT
bundle="$build_dir/Switchly.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
browser="$bundle/Contents/Helpers/Switchly.app"
mkdir -p "$browser/Contents/MacOS" "$browser/Contents/Resources"
xcrun swift scripts/MakeIcon.swift "$build_dir"
iconutil -c icns "$build_dir/AppIcon.iconset" -o "$bundle/Contents/Resources/AppIcon.icns"
cp "$bundle/Contents/Resources/AppIcon.icns" "$browser/Contents/Resources/AppIcon.icns"
cp "$build_dir/AppIcon.iconset/icon_256x256.png" "$project_root/dist/Switchly-icon.png"
xcrun swiftc -swift-version 6 -O -parse-as-library -target "$architecture-apple-macosx14.0" -D ACCOUNT_BROWSER Shared/*.swift Sources/AccountUsage.swift Sources/UsageDashboardView.swift Helpers/AccountBrowser/*.swift -o "$browser/Contents/MacOS/AccountBrowser"
cp Helpers/AccountBrowser/Info.plist "$browser/Contents/Info.plist"
for key in CFBundleShortVersionString CFBundleVersion; do
    plutil -replace "$key" -string "$(plutil -extract "$key" raw Resources/Info.plist)" "$browser/Contents/Info.plist"
done
codesign --force --sign "$signing_identity" --entitlements Helpers/AccountBrowser/AccountBrowser.entitlements "$browser"
installer="$bundle/Contents/Helpers/InstallUpdate"
cp scripts/InstallUpdate.swift "$build_dir/main.swift"
xcrun swiftc -O -target "$architecture-apple-macosx14.0" "$build_dir/main.swift" Shared/UpdateVersion.swift -o "$installer"
codesign --force --sign "$signing_identity" --identifier local.gpt20x.install-update "$installer"
xcrun swiftc -swift-version 6 -O -parse-as-library -target "$architecture-apple-macosx14.0" Shared/*.swift Sources/*.swift -o "$bundle/Contents/MacOS/Switchly"
cp Resources/Info.plist "$bundle/Contents/Info.plist"
plutil -lint "$bundle/Contents/Info.plist"
codesign --force --sign "$signing_identity" --identifier local.gpt20x.switcher "$bundle"
codesign --verify --strict --deep "$bundle"
scripts/make-dmg.sh "$bundle" "$project_root/dist/Switchly.dmg"
product="$build_store/Switchly.app"
# Stage the entire signed bundle before replacing it. Running processes keep their original executable.
if [[ -e "$product" ]]; then mv "$product" "$build_dir/previous.app"; fi
if ! mv "$bundle" "$product"; then
    if [[ -e "$build_dir/previous.app" ]]; then mv "$build_dir/previous.app" "$product"; fi
    exit 1
fi
codesign --verify --strict "$product"
ditto -c -k --keepParent "$product" "$build_dir/Switchly-macOS.zip"
mv -f "$build_dir/Switchly-macOS.zip" "$project_root/dist/Switchly-macOS.zip"
scripts/archive-legacy-builds.sh
echo "已构建 $product"
if [[ "$#" -eq 0 && ( -d "/Applications/Switchly.app" || -d "/Applications/GPT20X.app" ) ]]; then
    "$product/Contents/Helpers/InstallUpdate" "$product"
fi
