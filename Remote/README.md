# Switchly Remote

一台在线的 Mac、一个 HTTPS 域名和一台 Linux 服务器即可使用。手机和 Mac 都主动连接服务器，Mac 无需开放入站端口。一台 Mac 可以同时配对多个 App 和浏览器。每份配对独立连接，同一份配对同时只允许一个活动页面。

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

Mac 打开「设置 → 手机控制」，填写域名及对应的中继访问令牌。点「生成配对码」，在 5 分钟内用手机相机扫描。二维码配对后隐藏。手机网页可添加到主屏幕。如果系统将主屏幕应用与浏览器分开存储，请先添加到主屏幕，再在主屏幕应用粘贴配对链接。使用 [Android App](android/README.md) 时，点「扫码配对」并核对域名。每个新设备都从 Mac 点「添加设备」获取独立配对码。原有配对可沿用。

配对后手机能阅读本机 Codex 工作内容、发起任务、批准提交到当前连接的操作及切换账号。Mac 的设备列表显示名称、在线状态和上次在线时间，可重命名或移除指定设备。手机在线解除配对会通知 Mac。离线解除只清除本地密钥，仍需在 Mac 移除对应设备。遗失手机或泄露链接后请立即移除对应配对。

配对记录没有固定数量上限。中继默认允许 1024 条并发 WebSocket 连接，每份配对占用一条 Mac 连接，手机在线时再占一条。可按服务器容量和文件描述符限制调整 `SWITCHLY_MAX_CONNECTIONS`。

- 配对链接的片段包含随机密钥，手机在读取后移除该片段。Mac 将配对存入钥匙串，手机通过 IndexedDB 存储不可导出的 Web Crypto 密钥。
- 每次连接使用双方随机数和 HMAC-SHA256 验证持钥并生成方向独立的会话密钥。每条消息按顺序使用 AES-GCM 加密。中继转发密文，能看到连接地址、通道标识、数据量与时间。中继还提供手机端代码，只使用自己信任的服务器。
- 每个配对的中继内存快照最多包含 80 个对话标题和 24 个对话，每个对话最多 600 条记录。按最近内容优先保留，单份密文上限 2 MiB。快照包含文字、问答、活动摘要和文件名，不含图片文件、草稿、未决审批或可执行的操作。Mac 使用独立的密钥和随机数加密，手机离线只读。
- 快照在最后更新 30 分钟后过期，在线移除配对时清除。中继重启会丢弃所有快照，容量上限为 512 份、合计 64 MiB。重新连接会建立新会话。
- Switchly 的远程接口不传输账号登录凭据或验证器密钥。你主动写入对话、文件和命令输出中的内容可能在手机显示。附件分块上传至 Mac 临时目录，实际容量取决于设备空间与模型限制。
- 批量配置 Mac 时，可选用权限为 0600 的 `~/Library/Application Support/Switchly/relay.json`，包含字符串字段 `host` 和 `token`。只会为相匹配的域名读取令牌。该文件不包含手机配对密钥。

## 使用范围

[桌面手机控制设置和移动端截图](../docs/screenshots/README.md)

- 手机可在「设置」选择「跟随」或「引导」，也可在暂停的任务中点「继续任务」。Mac 和手机需同时在线。
- 桌面独占任务需要在 Mac「设置 → 手机控制」打开「允许手机引导和继续桌面任务」并授予辅助功能权限。保持原对话打开且窗口未最小化，ChatGPT 可在后台。Switchly 按任务和消息核对操作目标，已有其他待发消息时请先处理。

- 手机优先使用桌面记录的项目分配，再根据项目目录匹配。已存档的本地对话不在列表内。
- Switchly 对桌面会话文件做只读增量跟踪。独占任务的更新速度取决于记录写入时间。网页回到前台时会核对连接并同步最新状态。
- 共享服务收到提问后可直接返回答案。异步提问会显示独立卡片，提交时先核对对应轮次是否仍在执行。任务已结束、暂停或失败时，未回答的题目收起为只读记录。已填写但未确认的回答保存在本机，可点「放入草稿」取回。只有手动发送消息才会开始下一轮。
- 桌面独占正在执行的任务时，可在「设置 → 手机控制」开启「允许手机操作桌面提问卡片」并授予辅助功能权限。请让原对话留在前台并显示第一题。在手机上逐题选择或填写，最后点「提交回答」。附带补充说明时，选项与说明会一起填入对应题目的自定义回答框。Switchly 逐题核对，收到全部回答的回执后才确认。桌面已有其他输入、控件无法识别或需要独占审批时，请在 Mac 上核对。
- 手机独立进程还有任务时，可选「任务结束后切换」。普通网页聊天和桌面专用交互组件无法全部同步。

## 本地构建

使用 Go、Node.js 24 和 npm。在 Remote 目录执行 `./package.sh`，将生成两个 Linux 架构的安装包。脚本从 Caddy 官方 Release 获取固定版本，校验 SHA-256。仅测试中继可在 relay 目录执行 `go test -race ./...`。在仓库根目录运行 `./scripts/check.sh` 测试 Swift 消息加密、Codex 模拟服务和 Mac 功能。
