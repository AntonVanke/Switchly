#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
store="$project_root/.build/Switchly.noindex"
register=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
for name in GPT20X Switchly; do
    bundle="$project_root/dist/$name.app"
    plist="$bundle/Contents/Info.plist"
    [[ -d "$bundle" && ! -L "$bundle" && -f "$plist" ]] || continue
    [[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == "local.gpt20x.switcher" ]] || continue
    [[ "$(plutil -extract CFBundleExecutable raw "$plist")" == "$name" ]] || continue
    codesign --verify --deep --strict "$bundle" 2>/dev/null || continue
    if /usr/sbin/lsof -t +D "$bundle" >/dev/null 2>&1; then
        echo "正在使用 $bundle，保留至下次构建。"
        continue
    fi
    mkdir -p "$store"
    archive="$(mktemp -d "$store/previous.XXXXXXXX")"
    for candidate in "$bundle/Contents/Helpers/AccountBrowser.app" "$bundle/Contents/Helpers/Switchly.app" "$bundle"; do
        if [[ -d "$candidate" ]]; then "$register" -u "$candidate" >/dev/null 2>&1 || true; fi
    done
    mv "$bundle" "$archive/$name.app"
    echo "已归档 $name.app 至 $archive"
done
