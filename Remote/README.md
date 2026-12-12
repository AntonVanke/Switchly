# Switchly Remote

一台在线的 Mac、一个 HTTPS 域名和一台 Linux 服务器即可使用。手机和 Mac 都主动连接服务器，Mac 无需开放入站端口。每次配对同时支持一台 Mac 和一个活动的手机页面。

## 使用 Linux 安装包

1. 将子域名的 A 记录指向服务器的公网 IPv4，放行 TCP 80 和 443。若配置 AAAA，确认 IPv6 也可访问。
2. 从 [GitHub Release](https://github.com/AntonVanke/Switchly/releases/latest) 下载与系统架构匹配的 `Switchly-Remote-linux-amd64.tar.gz` 或 `Switchly-Remote-linux-arm64.tar.gz`。安装包包括中继、手机网页和 Caddy。
3. 在使用 systemd 的 Debian、Ubuntu 或 CentOS Stream 服务器上解压。进入解压后的目录，在 root 终端执行下列命令。将示例域名改为你的域名。

```sh
export SWITCHLY_DOMAIN=switchly.example.com
./install.sh --check
read -rs -p 'Mac 中继访问令牌（32 到 256 位） ' SWITCHLY_MAC_TOKEN
export SWITCHLY_MAC_TOKEN
./install.sh
unset SWITCHLY_MAC_TOKEN
```

建议在密码管理器中生成随机的 64 位十六进制令牌，留空会允许其他 Mac 使用此中继。安装程序将可执行文件和配置保存在 `/opt/switchly-remote`，启用 `switchly-caddy` 和 `switchly-relay` 两个服务。网页和 WebSocket 分别位于 `/` 和 `/ws`。通过 `https://switchly.example.com/healthz` 检查 HTTPS，预期返回 `ok`。

升级时重新执行安装命令。未提供新令牌时沿用原令牌。执行 `./install.sh --rollback` 可回退到上次部署，首次安装后回退会停用服务。

## 使用 Docker Compose

在项目的 Remote 目录创建仅自己可读的 `.env`，填写 `SWITCHLY_DOMAIN` 和 `SWITCHLY_MAC_TOKEN`。执行 `docker compose up -d --build`。如果已经运行反向代理，只启动 `docker compose up -d --build relay`，将该域名代理到 `127.0.0.1:18080`，保留 Host、Origin 和 WebSocket 升级头。

## 配对与权限

Mac 打开「设置 → 手机控制」，填写域名及对应的中继访问令牌。点「生成配对码」，在 5 分钟内用手机相机扫描。二维码配对后隐藏。手机网页可添加到主屏幕。如果系统将主屏幕应用与浏览器分开存储，请先添加到主屏幕，再在主屏幕应用粘贴配对链接。切换手机时先在 Mac 解除原配对。

配对后手机能阅读本机 Codex 工作内容、发起任务、批准提交到当前连接的操作及切换账号。手机端清除配对会删除该浏览器内的密钥。在 Mac 上解除配对才会使旧密钥失效。遗失手机或泄露链接后请立即在 Mac 解除配对。

- 配对链接的片段包含随机密钥，手机在读取后移除该片段。Mac 将配对存入钥匙串，手机通过 IndexedDB 存储不可导出的 Web Crypto 密钥。
- 每次连接使用双方随机数和 HMAC-SHA256 验证持钥并生成方向独立的会话密钥。每条消息按顺序使用 AES-GCM 加密。中继转发密文，能看到连接地址、通道标识、数据量与时间。中继还提供手机端代码，只使用自己信任的服务器。
- Switchly 的远程接口不传输账号登录凭据或验证器密钥。你主动写入对话、文件和命令输出中的内容可能在手机显示。上传附件合计限 8 MB，普通文件会存入本机临时目录供任务读取。
- 批量配置 Mac 时，可选用权限为 0600 的 `~/Library/Application Support/Switchly/relay.json`，包含字符串字段 `host` 和 `token`。只会为相匹配的域名读取令牌。该文件不包含手机配对密钥。

## 使用范围

从手机发起的 Codex 任务可接收实时消息、运行状态和交互请求。已存档的本地对话不在列表内。外部进程独占的任务仅能同步已保存的内容，普通网页聊天和桌面专用交互组件无法全部同步。Mac 上继续受支持的桌面任务需要先开启「切换后继续正在执行的本地对话」。手机独立进程还有任务时，可选「任务结束后切换」。网页切到后台可能暂停连接，恢复前台后会重新同步。

## 本地构建

使用 Go、Node.js 24 和 npm。在 Remote 目录执行 `./package.sh`，将生成两个 Linux 架构的安装包。脚本从 Caddy 官方 Release 获取固定版本，校验 SHA-256。仅测试中继可在 relay 目录执行 `go test -race ./...`。在仓库根目录运行 `./scripts/check.sh` 测试 Swift 消息加密、Codex 模拟服务和 Mac 功能。
