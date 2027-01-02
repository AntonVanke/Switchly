# Switchly · Xiaomi Watch S3

面向国行蓝牙版 Xiaomi Watch S3、HyperOS 2.0 和配套的 Android 手机。手表通过小米运动健康与手机 Switchly 通信，沿用手机与 Mac 的配对。建议三端使用同一版本。S3 适配目前为实验性功能，签名、编译产物和模拟通信已验证，尚未验证实体 S3 的安装、授权、手势和蓝牙传输。

[手表 RPK](https://github.com/AntonVanke/Switchly/releases/latest/download/Switchly-S3.rpk) · [手机 APK](https://github.com/AntonVanke/Switchly/releases/latest/download/Switchly.apk) · [Mac DMG](https://github.com/AntonVanke/Switchly/releases/latest/download/Switchly.dmg) · [圆屏设计稿](../../docs/watch-s3/overview.png)

## 安装与连接

手机安装 [Switchly.apk](https://github.com/AntonVanke/Switchly/releases/latest/download/Switchly.apk) 即可使用蓝牙直装，无需另装 AstroBox 或单独下载 RPK。APK 内置同版本签名的 `Switchly-S3.rpk`。发布页的 `Switchly-Watch.apk` 供 Android 手表使用。

### 从小米账号同步并安装

自 0.38.0 起，首次成功同步后，手机会加密保存获得授权的 S3。以后在「安装到手表」点「选择手表并安装」，直接从下面第 4 步继续。重启手机、覆盖升级和退出小米账号后都可使用已保存的授权。

首次请使用绑定这块表的中国大陆区小米账号，并保留手机和手表原有的蓝牙配对。账号同步采用非官方兼容接口，小米可能调整授权或返回内容。真实账号与国行 S3 的完整流程仍待验证。

1. 在「设置 → 设备 → 安装到手表」点「登录小米账号并同步」。未配对 Mac 时，首页也有「安装到手表」。
2. 点「在本机确认」，在小米账号页面完成登录或确认。也可以用已登录小米账号的另一台设备扫码确认。只确认你刚刚发起的登录。若小米要求额外安全验证，按页面提示完成后重新登录。
3. 返回 Switchly。首次使用时允许「附近设备」权限。手机将列出同步到的 S3，按完整蓝牙地址标注已配对状态。选择自己的手表，确认型号和地址。服务返回有效 AuthKey 时，Switchly 会自动保存并使用它。手动输入的密钥仅用于本次安装。
4. 先在小米运动健康同步数据。如连接被占用，请暂时断开该连接，保持手机蓝牙开启，保留绑定。点「开始安装」，让 Switchly 保持在前台。传输完成后继续等待手表安装回执。若中途停止等待，请到手表上核对结果。
5. 恢复小米运动健康连接，手机 Switchly 与 Mac 配对后点「开启手表连接并检测」或「检查安装状态」，按提示允许设备管理。检测到应用后可点「在手表上打开」。[小米互联 SDK](https://iot.mi.com/vela/quickapp/zh/features/network/interconnect.html)支持检测、启动与消息通信，检测结果只表示应用存在，不能确认更新到了哪个版本。
6. 首次收发成功后，手机显示「已与手表通信」。锁屏后需要继续使用时，开启「任务提醒与后台连接」，允许通知和后台运行。在 Mac 的「设置 → 手机控制」中开启「允许手机操作桌面提问卡片」，检查辅助功能权限。

### 账号和设备数据

- 账号确认由小米处理，Switchly 不提供小米密码输入框。系统浏览器或小米应用可能保留自身的登录状态。Switchly 只请求本次登录和设备列表，不请求步数、运动记录或其他健康数据，不读取小米运动健康的本地文件。
- Android 原生层使用 [Android Keystore](https://developer.android.com/privacy-and-security/keystore) 生成本应用专用的 AES-256 密钥，以 GCM 加密账号标识摘要、手表名称、完整蓝牙地址和 AuthKey。密文存放于[应用免备份目录](https://developer.android.com/identity/data/autobackup)。网页界面只接收同步状态、数量和操作结果。设备授权和小米登录信息不会传给 Mac 或 Switchly 中继。
- Switchly 不保存小米密码和登录票据。开始安装、退出账号、登录所在的页面销毁或首次同步成功满 15 分钟时，Switchly 结束本次在线会话。安装时只有选中手表的密钥用于蓝牙认证。退出账号后，使用这台已解锁手机的人仍能为已配对手表安装 Switchly。
- 新增手表、重新绑定或设备授权变化时，请点「重新同步设备」。在线会话结束后需要再次确认小米账号。登录失败、未返回任何有效授权或换账号时，应用会保留原记录。
- 「移除本地手表」需要再次确认，随后退出当前会话并删除本机所有手表记录及专用加密密钥，保留小米运动健康的绑定和蓝牙配对。换账号同步前请先移除。换手机、卸载或清除应用数据后须重新登录同步。

### 如果无法安装

- **浏览器显示登录验证失败（70016）或一大段原始数据**。升级到 0.38.0 或以上，关闭旧登录页，从 Switchly 重新发起登录。也可以用另一台设备扫码确认。请勿分享包含临时票据的页面内容。
- **无法读取本地手表记录**。先点「重新读取本地手表」。若记录始终无法恢复，点「移除本地手表」后再登录同步。
- **未找到匹配的手表**。确认这是绑定 S3 的大陆区账号，在小米运动健康同步后点「重新同步设备」。
- **本机未配对**。检查手机系统的经典蓝牙配对和小米运动健康的绑定。不要为安装清空手表或解除原有绑定。
- **未获授权**。小米没有为这块表返回可用的设备密钥。可以核对账号后重新同步。如果已有合法取得的 AuthKey，可点「使用设备密钥安装」，在手机原生窗口输入 32 位十六进制值。请不要把密钥、二维码或验证码发给别人。

### 手动安装

在「安装到手表」页面点「保存 RPK 到手机」。如果小米运动健康有「我的 → 关于 → Debug → 第三方应用」，输入 `com.antonvanke.switchly`，点「Install third app」并选择保存的文件。小米的[真机调试说明](https://iot.mi.com/vela/quickapp/zh/guide/other/faq.html)采用带调试入口的版本，普通版可能没有该入口。缺少 AuthKey 和这一入口时，当前版本无法通过普通版小米运动健康完成本地安装。

### 蓝牙实现和验证范围

Switchly 使用独立的 Java 实现，通过 Android 公开的安全 RFCOMM 接口连接已配对设备。安装器只发送 APK 内置的 Switchly RPK。协议互操作参考 AstralSightStudios 及其贡献者发布的 [AstroBox 设备连接说明](https://abox.run/docs/usage/connection)、[蓝牙服务选择](https://github.com/AstralSightStudios/AstroBox-NG-Plugin-BtClassicSpp/blob/1e54ac06cf4451288a1540c23aadf1d2e85ddd98/android/src/main/java/SppTransport.kt#L516-L544)、[应用安装流程](https://github.com/AstralSightStudios/AstroBox-NG-Module-Core/blob/0c130ee8b4c2b86383886bd6172e1b7cab77eaec/src/device/xiaomi/components/install.rs)及[消息定义](https://github.com/AstralSightStudios/AstroBox-NG-Module-Pb/blob/624068c2089e40d30069e31a37c9fc19297b5bf4/protos/xiaomi/wear_thirdparty_app.proto)。APK 包含[参考来源](../android/S3-REFERENCES.txt)和 Bouncy Castle 许可。

账号互操作参考 [AstroBox 账号模块](https://github.com/AstralSightStudios/AstroBox-NG-Module-Account/blob/4f6c48d367406d38113dc228afb67ecb2cad25e8/src/xiaomi.rs)、[设备同步请求](https://github.com/AstralSightStudios/AstroBox-Public/blob/616c5dbcc6653b8c124337122396d18226bfbd8c/src-tauri/src/frontapi.rs#L812-L840)、[设备授权关联](https://github.com/AstralSightStudios/AstroBox-Public/blob/616c5dbcc6653b8c124337122396d18226bfbd8c/src/components/LoginDialog/LoginDialog.tsx#L133-L138)，以及 Jenwein 的 [mifit 登录流程](https://github.com/Jenwein/mifit/blob/65c984f55eaba804824bc3720cdc80e85db7e891/src/mifit/auth/qr.py)。Switchly 独立实现 Android 客户端，不依赖 AstroBox 的应用或后台服务。

正式签名的 APK 已在 Android 16 模拟器上从 0.37.0 覆盖升级至 0.38.0。「在本机确认」能打开小米账号网页登录表单。另一个无联网权限的测试包使用合成账号和两块同名手表，验证了本机加密存储、退出登录、强制关闭、覆盖升级、同步失败、账号隔离、读取重试和确认移除。第二台模拟器通过系统蓝牙接收同版 RPK、逐字节核对并模拟回执。尚未使用真实账号完成确认和设备同步，也未验证国行 S3 的蓝牙服务、固件安装许可、签名接受或与小米运动健康的连接切换。

## 手表操作

- 左右滑动切换任务、额度与速度。点任务标题换任务，点「最近活动」看最近三条记录。长列表上下滑动翻页。
- 点待回答按钮逐题选择，长按查看完整选项，核对页点某一项可改选。每次提交前手机会重新核对原题和选项顺序。多选、自由输入和过长的题目可转到手机，审批需在 Mac 处理。
- 看到「Mac 已收到」表示本次回答已确认。连接中断后可点「核对状态」，重新打开应用也只查询原回执。若查不到回执，先在手机检查原任务，再按提示清除手表上的记录。清除记录不会提交回答。
- 额度页点某个周期可对比各账号，切换账号需在手机上再次确认。手机端接手请求保留 5 分钟。速度页点图表查看均速和基线。缺少的读数显示为「-」。

## 构建和验证

使用 Node.js 24、npm、JDK 21、Android SDK 36、Build Tools 36.0.0 及 OpenSSL。先配置[手机端构建环境与签名](../android/README.md#构建)。[小米互联接口](https://iot.mi.com/vela/quickapp/zh/features/network/interconnect.html)要求两端包名、签名一致。构建时从手机的 PKCS12 读取签名身份，校验 RPK 内外层签名、文件摘要、包名、版本和 APK 证书。图标已经入库，只有重新生成图标时需要为 `tools/icons.cjs` 安装 sharp。

在仓库根目录运行以下命令。

```sh
Remote/android/build.sh
node Remote/xiaomi/tools/test-screen.mjs
node Tests/XiaomiWatchChecks.mjs
```

产物为 `dist/Switchly-S3.rpk` 与 `dist/Switchly.apk`。Android 脚本一次构建两个安装包并校验内置 RPK 与独立文件逐字节相同。只需手表包时可单独运行 `Remote/xiaomi/build.sh`，重新编译的时间戳会变化。跨端测试加载 RPK 内的真实页面代码，使用 Java 分片和手机端通信逻辑，模拟小米互联及 Mac 回执。安装好 `Remote/web` 的 npm 依赖后，用 `node Tests/XiaomiPhoneChecks.mjs /path/to/Electron` 测试手机消息端口和接手确认。
