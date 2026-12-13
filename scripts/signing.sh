#!/bin/bash
set -euo pipefail

signing_dir="${SWITCHLY_MAC_SIGNING_DIR:-$HOME/Library/Application Support/Switchly/Signing/macOS}"
archive="$signing_dir/Switchly.p12"
passfile="$signing_dir/store.pass"

create_signer() (
    umask 077
    mkdir -p "$signing_dir"
    [[ ! -e "$archive" && ! -e "$passfile" ]] || { echo '本机签名已存在'; exit 1; }
    temp=$(mktemp -d "$signing_dir/.init.XXXXXXXX")
    trap 'for item in config pass key leaf archive; do if [[ -f "$temp/$item" ]]; then unlink "$temp/$item"; fi; done; rmdir "$temp"' EXIT
    cat >"$temp/config" <<'CERT'
[req]
prompt = no
distinguished_name = dn
x509_extensions = signing
[dn]
CN = Switchly Release Signing
[signing]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
CERT
    /usr/bin/openssl rand -hex 32 > "$temp/pass"
    /usr/bin/openssl req -newkey rsa:3072 -config "$temp/config" -nodes -sha256 -x509 -days 5475 \
        -keyout "$temp/key" -out "$temp/leaf"
    /usr/bin/openssl pkcs12 -export -inkey "$temp/key" -in "$temp/leaf" -out "$temp/archive" -passout "file:$temp/pass"
    mv "$temp/pass" "$passfile"
    mv "$temp/archive" "$archive"
)

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    [[ "${1:-}" == --init ]] || { echo 'scripts/signing.sh --init'; exit 2; }
    create_signer
    exit
fi

signer_keychain=''
clear_signer() {
    if [[ -n "$signer_keychain" ]]; then
        /usr/bin/security delete-keychain "$signer_keychain" >/dev/null 2>&1 || true
        local dir="${signer_keychain%/*}"
        for file in "$dir/temp.p12" "$dir/leaf.crt"; do
            if [[ -f "$file" ]]; then unlink "$file"; fi
        done
        rmdir "$dir"
        signer_keychain=''
    fi
}

prepare_signer() {
    if [[ -n "${SWITCHLY_SIGN_IDENTITY:-}" ]]; then
        signer=(/usr/bin/codesign --force --sign "$SWITCHLY_SIGN_IDENTITY")
        return
    fi
    if [[ ! -e "$archive" && ! -e "$passfile" ]]; then
        signer=(/usr/bin/codesign --force --sign -)
        return
    fi
    [[ -s "$archive" && -s "$passfile" ]] || { echo '本机签名文件不完整'; exit 1; }
    local dir fingerprint temp_pass
    fingerprint=$(/usr/bin/openssl pkcs12 -in "$archive" -passin "file:$passfile" -nokeys |
        /usr/bin/openssl x509 -noout -fingerprint -sha1 | cut -d= -f2 | tr -d :)
    temp_pass=$(/usr/bin/openssl rand -hex 32)
    dir=$(mktemp -d "$signing_dir/.session.XXXXXXXX")
    signer_keychain="$dir/build.keychain-db"
    /usr/bin/security create-keychain -p "$temp_pass" "$signer_keychain"
    /usr/bin/security unlock-keychain -p "$temp_pass" "$signer_keychain"
    /usr/bin/openssl pkcs12 -in "$archive" -passin "file:$passfile" -nokeys -out "$dir/leaf.crt"
    /usr/bin/openssl pkcs12 -in "$archive" -passin "file:$passfile" -nodes -nocerts | \
        /usr/bin/openssl pkcs12 -export -inkey /dev/stdin -in "$dir/leaf.crt" -out "$dir/temp.p12" -passout "pass:$temp_pass"
    /usr/bin/security import "$dir/temp.p12" -k "$signer_keychain" -P "$temp_pass" -T /usr/bin/codesign >/dev/null
    unlink "$dir/temp.p12"
    unlink "$dir/leaf.crt"
    /usr/bin/security set-key-partition-list -S apple-tool:,apple: -s -k "$temp_pass" "$signer_keychain" >/dev/null
    signer=(/usr/bin/codesign --force --keychain "$signer_keychain" --sign "$fingerprint")
}
