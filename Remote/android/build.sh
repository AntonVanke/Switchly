#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
root="$(cd ../.. && pwd)"
tools="$root/.build/android-tools"
signing="${SWITCHLY_SIGNING_DIR:-$HOME/Library/Application Support/Switchly/Signing/Android}"
keystore="$signing/Switchly.p12"
password="$signing/store.pass"

if [[ ${1:-} == --init-signing-key ]]; then
    umask 077
    mkdir -p "$signing"
    [[ ! -e "$keystore" && ! -e "$password" ]] || { echo "签名文件已存在" >&2; exit 1; }
    openssl rand -hex 32 > "$password"
    keytool -genkeypair -keystore "$keystore" -storetype PKCS12 -alias switchly \
        -storepass:file "$password" -keyalg RSA -keysize 3072 -validity 10000 \
        -dname "CN=Switchly, O=Switchly"
    exit
fi

sdk="${ANDROID_HOME:?请设置 ANDROID_HOME}"
platform="$sdk/platforms/android-36/android.jar"
export PATH="$sdk/build-tools/36.0.0:$PATH"
[[ -s "$keystore" && -s "$password" ]] || { echo "请配置签名文件，首次构建可用 --init-signing-key" >&2; exit 1; }
mkdir -p "$tools" "$root/dist"
tmp=$(mktemp -d "$tools/build.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp"/{classes,dex,assets/licenses,assets/watch,res/drawable-xxxhdpi}
fetch() {
    if [[ ! -s "$tools/$1" ]]; then
        curl -fsSL --retry 3 "$2" -o "$tmp/$1"
        mv "$tmp/$1" "$tools/$1"
    fi
    [[ $(shasum -a 256 "$tools/$1" | cut -d' ' -f1) == "$3" ]] || { echo "$1 校验失败" >&2; exit 1; }
}
fetch zxing.jar https://repo.maven.apache.org/maven2/com/google/zxing/core/3.5.4/core-3.5.4.jar \
    71de5d89341b5fcf5dd89da7f44e84d825d0e084cdf3ec77c9abe26b0f0ceb13
fetch zxing.LICENSE https://raw.githubusercontent.com/zxing/zxing/zxing-3.5.4/LICENSE \
    3f62881f0566227a24b12e5a754cc79f39aaa94883038e95c94812e1f50af42f
fetch xms-wearable-1.4.zip https://cdn.cnbj3-fusion.fds.api.mi-img.com/quickapp-vela/interconnect_dev_test_demo.zip \
    8e3d74eebda558e2bef45e32f0965c5b77ef939a06cdc55136929f9427a95ca7
unzip -p "$tools/xms-wearable-1.4.zip" interconnect_dev_test_demo/libs/xms-wearable-lib_1.4_release.aar > "$tmp/xms.aar"
unzip -p "$tmp/xms.aar" classes.jar > "$tmp/xms.jar"

if [[ ${1:-} == --web-dist ]]; then
    web="$root/Remote/web"
else
    web="$tmp/web"
    mkdir "$web"
    cp -R ../web/{package*.json,index.html,tsconfig.json,public,src} "$web/"
    (cd "$web" && npm ci --no-fund --no-audit && npm run build)
fi
../xiaomi/build.sh --stage "$tmp/xiaomi"
cp "$tmp/xiaomi/Switchly-S3.rpk" "$tmp/assets/watch/"
cp -R "$web/dist" "$tmp/assets/web"
cp "$root/Resources/UpdateSigner.cer" "$tmp/assets/"
cp "$tools/zxing.LICENSE" "$tmp/assets/licenses/ZXing"
cp "$root/LICENSE" "$tmp/assets/licenses/Switchly"
(cd "$web" && node --input-type=module <<'JS'
import {readFileSync, existsSync} from 'node:fs'
const modules = JSON.parse(readFileSync('package-lock.json')).packages
for (const [path,pkg] of Object.entries(modules)) {
    if (!path || pkg.dev) continue
    const license = ['LICENSE','LICENSE.md','LICENSE.txt','license','license.md','LICENSE-MIT','LICENSE-MIT.txt'].find(x => existsSync(path + '/' + x))
    console.log(path.replace('node_modules/',''),pkg.version,pkg.license)
    if (license) console.log(readFileSync(path + '/' + license,'utf-8'))
}
JS
) > "$tmp/assets/licenses/web.txt"
cp -R res/. "$tmp/res/"
cp "$web/public/icon-192.png" "$tmp/res/drawable-xxxhdpi/icon.png"
aapt2 compile --dir "$tmp/res" -o "$tmp/resources.zip"
aapt2 link -I "$platform" --manifest AndroidManifest.xml -A "$tmp/assets" \
    "$tmp/resources.zip" -o "$tmp/app.apk"
version=$(sed -n 's/.*android:versionName="\([^"]*\)".*/\1/p' AndroidManifest.xml)
echo "package com.antonvanke.switchly; final class BuildInfo { static final String VERSION = \"$version\"; }" > "$tmp/BuildInfo.java"

javac --release 11 -encoding UTF-8 -cp "$platform:$tools/zxing.jar:$tmp/xms.jar" -d "$tmp/classes" src/*.java "$tmp/BuildInfo.java"
javac --release 11 -cp "$tmp/classes" -d "$tmp/tests" tests/*.java
java -ea -cp "$tmp/classes:$tmp/tests" com.antonvanke.switchly.PairingTest
java -ea -cp "$tmp/classes:$tmp/tests" com.antonvanke.switchly.AndroidReleaseTest
java -ea -cp "$tmp/classes:$tmp/tests" com.antonvanke.switchly.S3FramesTest
jar cf "$tmp/classes.jar" -C "$tmp/classes" .
d8 --release --lib "$platform" --min-api 28 --output "$tmp/dex" "$tmp/classes.jar" "$tools/zxing.jar" "$tmp/xms.jar"
(cd "$tmp/dex" && zip -q ../app.apk classes.dex)
zipalign -f 4 "$tmp/app.apk" "$tmp/aligned.apk"
apksigner sign --ks "$keystore" --ks-pass "file:$password" --ks-key-alias switchly \
    --v4-signing-enabled false --out "$tmp/Switchly.apk" "$tmp/aligned.apk"
node "$tmp/xiaomi/verify-rpk.mjs" "$tmp/xiaomi/Switchly-S3.rpk" "$tmp/Switchly.apk"
mv -f "$tmp/Switchly.apk" "$tmp/xiaomi/Switchly-S3.rpk" "$root/dist/"
shasum -a 256 "$root/dist/Switchly.apk" "$root/dist/Switchly-S3.rpk"
