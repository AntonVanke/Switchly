#!/bin/bash
set +x
set -euo pipefail
umask 077
token_set=${SWITCHLY_MAC_TOKEN+x}
token=${SWITCHLY_MAC_TOKEN-}
unset SWITCHLY_MAC_TOKEN
base=/opt/switchly-remote
units=/etc/systemd/system
services=(switchly-relay.service switchly-caddy.service)
mode=${1:-install}
cd "$(dirname "$0")"

fail() { echo "$*" >&2; exit 1; }
[[ $# -le 1 && "$mode" =~ ^(install|--check|--rollback)$ ]] || fail "Usage: ./install.sh [--check|--rollback]"
[[ $EUID == 0 && -d /run/systemd/system && ( -f /etc/debian_version || -f /etc/redhat-release ) ]] || fail "需要以 root 在使用 systemd 的 Debian、Ubuntu 或 RHEL 系发行版上运行"
for tool in systemctl curl awk od flock; do command -v "$tool" >/dev/null || fail "缺少 $tool"; done
if [[ $mode != --check ]]; then
    exec 9>/run/switchly-remote-install.lock
    flock -n 9 || fail "已有安装正在进行"
fi

release_path() {
    local dir
    dir=$(readlink -e "$base/$1") || fail "无效的版本链接"
    [[ $dir == "$base/releases/"* && -f $dir/relay.env && -x $dir/switchly-relay && -x $dir/caddy ]] || fail "版本不完整"
    printf '%s' "$dir"
}
set_link() {
    ln -s "$2" "$base/.$1.$$"
    mv -Tf "$base/.$1.$$" "$base/$1"
}
start_services() {
    systemctl daemon-reload && systemctl enable "${services[@]}" &&
        systemctl restart "${services[@]}" || return 1
    for i in {1..12}; do
        sleep 1
        if systemctl is-active --quiet switchly-caddy && systemctl is-active --quiet switchly-relay &&
            [[ $(curl -fs --noproxy '*' --max-time 2 http://127.0.0.1:18080/healthz) == ok ]] &&
            curl -fs --noproxy '*' --max-time 2 http://127.0.0.1:18080/ >/dev/null; then return 0; fi
    done
    return 1
}
disable_services() {
    systemctl disable --now "${services[@]}"
    echo "已停用 Switchly，保留程序和证书"
}

old=
if [[ -e $base || -L $base ]]; then
    [[ ! -L $base && -f $base/.managed ]] || fail "$base 已被占用"
    old=$(release_path current)
    for service in "${services[@]}"; do
        [[ ! -L $units/$service && -f $units/$service ]] && grep -qx '# Switchly Remote' "$units/$service" ||
            fail "检测到其他 $service 配置"
    done
fi
if [[ $mode == --rollback ]]; then
    [[ -n $old ]] || fail "未发现 Switchly 部署"
    if [[ ! -L $base/previous ]]; then disable_services; exit 0; fi
    target=$(release_path previous)
else
    domain=${SWITCHLY_DOMAIN:-}
    max_connections=${SWITCHLY_MAX_CONNECTIONS:-}
    if [[ -z $max_connections && -n $old ]]; then
        max_connections=$(awk -F= '/^SWITCHLY_MAX_CONNECTIONS=/ {print $2}' "$old/relay.env")
    fi
    if [[ -n $max_connections ]]; then
        [[ $max_connections =~ ^[1-9][0-9]{0,9}$ && $max_connections -ge 2 && $max_connections -le 2147483647 ]] ||
            fail "SWITCHLY_MAX_CONNECTIONS 需要至少为 2 的正整数"
    fi
    [[ $domain =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$ && ${#domain} -le 253 ]] || fail "请设置 SWITCHLY_DOMAIN 为完整域名"
    [[ -z $token || ( ${#token} -ge 32 && ${#token} -le 256 && $token =~ ^[a-zA-Z0-9_./+=-]+$ ) ]] || fail "SWITCHLY_MAC_TOKEN 需要 32 至 256 个安全字符"
    [[ -s web/dist/index.html && -z $(find web/dist -type l -print -quit) && ! -L web/dist ]] || fail "请上传完整的 web/dist"
    case "$(uname -m)" in
        x86_64) machine=62 ;;
        aarch64) machine=183 ;;
        *) fail "仅支持 amd64 和 arm64" ;;
    esac
    for binary in bin/switchly-relay bin/caddy; do
        [[ -s $binary && ! -L $binary && $(od -An -tu2 -j18 -N2 "$binary") -eq $machine ]] || fail "$binary 缺失或架构不符"
    done
    if [[ -z $old ]]; then
        for service in "${services[@]}"; do
            [[ ! -e $units/$service && ! -L $units/$service && $(systemctl show -p LoadState --value "$service") == not-found ]] ||
                fail "$service 已被占用"
            if getent passwd "${service%.service}" >/dev/null; then fail "检测到同名系统用户"; fi
        done
        [[ ! -e /var/lib/switchly-caddy && ! -e /var/lib/private/switchly-caddy ]] || fail "检测到已有的 Caddy 数据目录"
        tables=(/proc/net/tcp)
        if [[ -r /proc/net/tcp6 ]]; then tables+=(/proc/net/tcp6); fi
        awk '$4=="0A" && $2 ~ /:(0050|01BB|46A0)$/ {exit 1}' "${tables[@]}" ||
            fail "TCP 80、443 或 18080 已被占用，请使用现有反向代理"
    fi
    if [[ $mode == --check ]]; then echo "预检通过 · $domain"; exit 0; fi

    install -d -m 0755 "$base" "$base/releases"
    target=$(mktemp -d "$base/releases/$(date -u +%Y%m%dT%H%M%SZ).XXXXXXXX")
    install -m 0755 bin/switchly-relay bin/caddy "$target/"
    cp -R web/dist "$target/public"
    chmod -R u=rwX,go=rX "$target/public"
    install -d -m 0755 "$base/updates"
    ln -s "$base/updates" "$target/public/updates"
    printf 'SWITCHLY_DOMAIN=%s\n' "$domain" > "$target/relay.env"
    if [[ -n $max_connections ]]; then
        printf 'SWITCHLY_MAX_CONNECTIONS=%s\n' "$max_connections" >> "$target/relay.env"
    fi
    if [[ -n $token ]]; then
        printf 'SWITCHLY_MAC_TOKEN=%s\n' "$token" >> "$target/relay.env"
    elif [[ -z $token_set && -n $old ]]; then
        awk '/^SWITCHLY_MAC_TOKEN=/' "$old/relay.env" >> "$target/relay.env"
    fi
    unset token
    cat > "$target/Caddyfile" <<EOF
{
    admin off
    servers {
        protocols h1 h2
    }
}
$domain {
    encode zstd gzip
    reverse_proxy 127.0.0.1:18080
}
EOF
    chmod 0644 "$target/Caddyfile"
    chmod 0755 "$target"
    "$target/caddy" adapt --adapter caddyfile --config "$target/Caddyfile" >/dev/null
fi

if [[ -z $old ]]; then
    for service in "${services[@]}"; do
        name=${service%.service}
        {
            cat <<EOF
# Switchly Remote
[Unit]
Description=Switchly Remote ($name)
Wants=network-online.target
After=network-online.target

[Service]
Type=exec
DynamicUser=yes
User=$name
WorkingDirectory=$base/current
UMask=0077
Restart=on-failure
RestartSec=3
ProtectSystem=strict
ProtectHome=yes
PrivateDevices=yes
PrivateTmp=yes
NoNewPrivileges=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictSUIDSGID=yes
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX AF_NETLINK
EOF
            if [[ $name == switchly-relay ]]; then
                cat <<EOF
CapabilityBoundingSet=
Environment=SWITCHLY_ADDR=127.0.0.1:18080
EnvironmentFile=$base/current/relay.env
ExecStart=$base/current/switchly-relay
EOF
            else
                cat <<EOF
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
StateDirectory=switchly-caddy
StateDirectoryMode=0700
Environment=HOME=/var/lib/switchly-caddy XDG_DATA_HOME=/var/lib/switchly-caddy XDG_CONFIG_HOME=/var/lib/switchly-caddy/config
ExecStart=$base/current/caddy run --config $base/current/Caddyfile --adapter caddyfile
EOF
            fi
            printf '\n[Install]\nWantedBy=multi-user.target\n'
        } > "$units/$service"
        chmod 0644 "$units/$service"
    done
    touch "$base/.managed"
fi

set_link current "$target"
if ! start_services; then
    if [[ -n $old ]]; then
        set_link current "$old"
        start_services || fail "启动失败，旧版本未能恢复"
        fail "启动失败，已恢复旧版本"
    fi
    disable_services
    fail "启动失败，检查 journalctl -u switchly-relay -u switchly-caddy"
fi
if [[ -n $old ]]; then set_link previous "$old"; fi
domain=$(awk -F= '/^SWITCHLY_DOMAIN=/ {print $2}' "$target/relay.env")
echo "本机健康检查通过 · https://$domain/healthz"
for i in {1..15}; do
    if [[ $(curl -fs --noproxy '*' --resolve "$domain:443:127.0.0.1" --max-time 3 "https://$domain/healthz") == ok ]]; then
        echo "HTTPS 证书验证通过"
        exit 0
    fi
    sleep 2
done
echo "HTTPS 尚未就绪，服务仍在运行，请检查 DNS 或 journalctl -u switchly-caddy" >&2
exit 2
