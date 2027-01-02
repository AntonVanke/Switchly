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
fetch bcprov-1.87.jar https://repo.maven.apache.org/maven2/org/bouncycastle/bcprov-jdk15to18/1.87/bcprov-jdk15to18-1.87.jar \
    0f1ae1e90adbdf1804f53c5bd3b5e43085ae367c0bd82f1035911a810d9e796d
# JVM tests need org.json. Android provides its own implementation at runtime.
fetch json-20250517.jar https://repo.maven.apache.org/maven2/org/json/json/20250517/json-20250517.jar \
    3ea61b2a06e31edf1c91134fe9106b0ebb16628be169f3db75bc7a2b06b45796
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
java -cp "$tools/bcprov-1.87.jar" org.bouncycastle.LICENSE > "$tmp/assets/licenses/BouncyCastle"
cp S3-REFERENCES.txt "$tmp/assets/licenses/"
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
code=$(sed -n 's/.*android:versionCode="\([^"]*\)".*/\1/p' AndroidManifest.xml)
echo "package com.antonvanke.switchly; final class BuildInfo { static final String VERSION = \"$version\"; static final int CODE = $code; }" > "$tmp/BuildInfo.java"

# Keep only the lightweight Bouncy Castle primitives used for device authentication.
javac --release 11 -encoding UTF-8 -cp "$tools/bcprov-1.87.jar" -d "$tmp/auth" src/S3Auth.java
jar cf "$tmp/auth.jar" -C "$tmp/auth" .
java -cp "$sdk/build-tools/36.0.0/lib/d8.jar" com.android.tools.r8.R8 --classfile --release \
    --lib "${JAVA_HOME:-$(/usr/libexec/java_home)}" --pg-conf s3-library.pro --output "$tmp/s3.jar" \
    "$tmp/auth.jar" "$tools/bcprov-1.87.jar"
sources=()
for source in src/*.java; do
    if [[ $source != src/S3Auth.java ]]; then sources+=("$source"); fi
done
javac --release 11 -encoding UTF-8 -cp "$platform:$tools/zxing.jar:$tmp/xms.jar:$tmp/s3.jar" \
    -d "$tmp/classes" "${sources[@]}" "$tmp/BuildInfo.java"
javac --release 11 -encoding UTF-8 -cp "$tmp/classes:$tools/json-20250517.jar:$tools/bcprov-1.87.jar:$tmp/s3.jar:$platform" -d "$tmp/tests" tests/*.java
for test in PairingTest AndroidReleaseTest S3FramesTest S3LinkTest S3TransferTest S3DeviceListTest MiAccountTest S3VaultTest; do
    java -ea -cp "$tmp/classes:$tmp/s3.jar:$tmp/tests:$tools/json-20250517.jar:$platform" "com.antonvanke.switchly.$test"
done
java -ea -cp "$tmp/classes:$tmp/tests:$tmp/s3.jar" \
    com.antonvanke.switchly.S3SessionTest "$tmp/assets/watch/Switchly-S3.rpk" "$code"
jar cf "$tmp/classes.jar" -C "$tmp/classes" .
d8 --release --lib "$platform" --min-api 28 --output "$tmp/dex" "$tmp/classes.jar" "$tools/zxing.jar" "$tmp/xms.jar" "$tmp/s3.jar"
(cd "$tmp/dex" && zip -q ../app.apk classes.dex)
zipalign -f 4 "$tmp/app.apk" "$tmp/aligned.apk"
apksigner sign --ks "$keystore" --ks-pass "file:$password" --ks-key-alias switchly \
    --v4-signing-enabled false --out "$tmp/Switchly.apk" "$tmp/aligned.apk"
node "$tmp/xiaomi/verify-rpk.mjs" "$tmp/xiaomi/Switchly-S3.rpk" "$tmp/Switchly.apk"
mv -f "$tmp/Switchly.apk" "$tmp/xiaomi/Switchly-S3.rpk" "$root/dist/"
shasum -a 256 "$root/dist/Switchly.apk" "$root/dist/Switchly-S3.rpk"
