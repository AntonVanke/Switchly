#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
root="$(cd ../.. && pwd)"
tools="$root/.build/android-tools/watch"
mkdir -p "$tools"
tmp=$(mktemp -d "$tools/build.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp"/{classes,tests,dex,assets/licenses,res/drawable-xxxhdpi,gen}
fetch() {
    local name=${1##*/}
    if [[ ! -s "$tools/$name" ]]; then
        curl -fsSL --retry 3 "$1" -o "$tmp/$name"
        mv "$tmp/$name" "$tools/$name"
    fi
    [[ $(shasum -a 256 "$tools/$name" | cut -d' ' -f1) == "$2" ]] || { echo "$name 校验失败" >&2; exit 1; }
}

repo=https://repo.maven.apache.org/maven2
fetch "$repo/org/json/json/20250517/json-20250517.jar" 3ea61b2a06e31edf1c91134fe9106b0ebb16628be169f3db75bc7a2b06b45796
javac --release 11 -encoding UTF-8 -cp "$tools/json-20250517.jar" -d "$tmp/tests" src/{WatchWire,WatchState}.java tests/*.java
java -ea -cp "$tmp/tests:$tools/json-20250517.jar" com.antonvanke.switchly.watch.WatchTest
if [[ ${1:-} == --test ]]; then exit 0; fi

sdk="${ANDROID_HOME:?请设置 ANDROID_HOME}"
platform="$sdk/platforms/android-36/android.jar"
export PATH="$sdk/build-tools/36.0.0:$PATH"
signing="${SWITCHLY_SIGNING_DIR:-$HOME/Library/Application Support/Switchly/Signing/Android}"
keystore="$signing/Switchly.p12"
password="$signing/store.pass"
[[ -s "$keystore" && -s "$password" ]] || { echo "未找到 Android 签名，请先配置 Remote/android 的签名" >&2; exit 1; }

fetch "$repo/com/squareup/okhttp3/okhttp-android/5.3.2/okhttp-android-5.3.2.aar" f1a78812ebeef4d45eee0dbeb4f27347210f564d2b8ee411f012ce8573b0a658
fetch "$repo/com/squareup/okio/okio-jvm/3.16.4/okio-jvm-3.16.4.jar" 2196b993cd34dbbd919e7e01f57a4781b58bee80f86106163e287c20343a96a7
fetch "$repo/org/jetbrains/kotlin/kotlin-stdlib/2.2.21/kotlin-stdlib-2.2.21.jar" 6558a3d233da56a20934b32159f9db5f86ed5816ef098f78a2c223dc6abb79dd
fetch https://www.apache.org/licenses/LICENSE-2.0.txt cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30
unzip -p "$tools/okhttp-android-5.3.2.aar" classes.jar > "$tmp/okhttp.jar"
unzip -p "$tools/okhttp-android-5.3.2.aar" assets/PublicSuffixDatabase.list > "$tmp/assets/PublicSuffixDatabase.list"
okio="$tools/okio-jvm-3.16.4.jar"
kotlin="$tools/kotlin-stdlib-2.2.21.jar"
cp "$root/LICENSE" "$tmp/assets/licenses/Switchly"
cp "$tools/Apache-2.0.txt" "$tmp/assets/licenses/"
printf '%s\n' "OkHttp 5.3.2 and Okio 3.16.4 — Square, Inc. (Apache-2.0)" "Kotlin Standard Library 2.2.21 — JetBrains (Apache-2.0)" > "$tmp/assets/licenses/libraries.txt"
cp -R res/. "$tmp/res/"
cp ../web/public/icon-192.png "$tmp/res/drawable-xxxhdpi/icon.png"
aapt2 compile --dir "$tmp/res" -o "$tmp/resources.zip"
aapt2 link -I "$platform" --manifest AndroidManifest.xml -A "$tmp/assets" --java "$tmp/gen" "$tmp/resources.zip" -o "$tmp/app.apk"
javac --release 11 -encoding UTF-8 -cp "$platform:$tmp/okhttp.jar:$okio:$kotlin" -d "$tmp/classes" src/*.java "$tmp/gen/com/antonvanke/switchly/watch/R.java"
jar cf "$tmp/classes.jar" -C "$tmp/classes" .
d8 --release --lib "$platform" --min-api 28 --output "$tmp/dex" "$tmp/classes.jar" "$tmp/okhttp.jar" "$okio" "$kotlin"
(cd "$tmp/dex" && zip -q ../app.apk classes*.dex)
zipalign -f 4 "$tmp/app.apk" "$tmp/aligned.apk"
apksigner sign --ks "$keystore" --ks-pass "file:$password" --ks-key-alias switchly \
    --v4-signing-enabled false --out "$tmp/Watch.apk" "$tmp/aligned.apk"
apksigner verify --verbose --print-certs "$tmp/Watch.apk"
mkdir -p "$root/dist"
mv -f "$tmp/Watch.apk" "$root/dist/Switchly-Watch.apk"
shasum -a 256 "$root/dist/Switchly-Watch.apk"
