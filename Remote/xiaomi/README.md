# Switchly · Xiaomi Watch S3

面向国行蓝牙版 Xiaomi Watch S3、HyperOS 2.0 和配套的 Android 手机。手表通过小米运动健康与手机 Switchly 通信，沿用手机与 Mac 的配对。建议三端使用同一版本。S3 适配目前为实验性功能，签名、编译产物和模拟通信已验证，尚未验证实体 S3 的安装、授权、手势和蓝牙传输。

[手表 RPK](https://github.com/AntonVanke/Switchly/releases/latest/download/Switchly-S3.rpk) · [手机 APK](https://github.com/AntonVanke/Switchly/releases/latest/download/Switchly.apk) · [Mac DMG](https://github.com/AntonVanke/Switchly/releases/latest/download/Switchly.dmg) · [圆屏设计稿](../../docs/watch-s3/overview.png)

## 安装与连接

手机安装 [Switchly.apk](https://github.com/AntonVanke/Switchly/releases/latest/download/Switchly.apk) 即可使用蓝牙直装，无需另装 AstroBox 或单独下载 RPK。APK 内置同版本签名的 `Switchly-S3.rpk`。发布页的 `Switchly-Watch.apk` 供 Android 手表使用。

**直装需要这块手表的设备授权密钥 AuthKey**，以及 Android 系统中已有的经典蓝牙配对。小米运动健康的日常互联授权和 Mac 配对码都不能代替 AuthKey。Switchly 没有集成小米账号同步，也不会读取其他应用的私有数据。没有密钥时，请保留手表现有绑定，可查看下方的手动安装方法。

1. 先在小米运动健康同步数据。如果它正在占用手表连接，请暂时断开连接，保持手机蓝牙开启。保留配对和绑定，无需重置手表。
2. 在 Switchly「设置 → 设备 → 安装到手表」点「选择手表并安装」。尚未配对 Mac 时，首页也有「安装到手表」。Android 12 及以上允许「附近设备」后，按名称和蓝牙地址末尾选中自己的 S3。这里只列出已配对且支持经典蓝牙的设备。
3. 在手机原生窗口输入这块表的 32 位十六进制 AuthKey，可带 `0x` 前缀。点「开始安装」。设备密钥只供本次手机蓝牙认证使用，不保存到文件，不传给网页、Mac 或中继。不要把密钥发给他人。
4. 保持 Switchly 在前台。传输完成后还要等待手表回执，只有成功回执才显示安装成功。「停止连接」会关闭本次蓝牙会话。若文件已经发完，在手表上核实结果。连接失败时请检查当前配对、蓝牙占用和手表固件，勿为此解除绑定或清除数据。
5. 恢复小米运动健康连接，手机 Switchly 与 Mac 配对后点「开启手表连接并检测」或「检查安装状态」，按提示允许设备管理。检测到应用后可点「在手表上打开」。[小米互联 SDK](https://iot.mi.com/vela/quickapp/zh/features/network/interconnect.html)支持检测、启动与消息通信，检测结果只表示应用存在，不能确认更新到了哪个版本。
6. 首次收发成功后，手机显示「已与手表通信」。锁屏后需要继续使用时，开启「任务提醒与后台连接」，允许通知和后台运行。在 Mac 的「设置 → 手机控制」中开启「允许手机操作桌面提问卡片」，检查辅助功能权限。

### 手动安装

在「安装到手表」页面点「保存 RPK 到手机」。如果小米运动健康有「我的 → 关于 → Debug → 第三方应用」，输入 `com.antonvanke.switchly`，点「Install third app」并选择保存的文件。小米的[真机调试说明](https://iot.mi.com/vela/quickapp/zh/guide/other/faq.html)采用带调试入口的版本，普通版可能没有该入口。缺少 AuthKey 和这一入口时，当前版本无法通过普通版小米运动健康完成本地安装。

### 蓝牙实现和验证范围

Switchly 使用独立的 Java 实现，通过 Android 公开的安全 RFCOMM 接口连接已配对设备。安装器只发送 APK 内置的 Switchly RPK。协议互操作参考 AstralSightStudios 及其贡献者发布的 [AstroBox 设备连接说明](https://abox.run/docs/usage/connection)、[蓝牙服务选择](https://github.com/AstralSightStudios/AstroBox-NG-Plugin-BtClassicSpp/blob/1e54ac06cf4451288a1540c23aadf1d2e85ddd98/android/src/main/java/SppTransport.kt#L516-L544)、[应用安装流程](https://github.com/AstralSightStudios/AstroBox-NG-Module-Core/blob/0c130ee8b4c2b86383886bd6172e1b7cab77eaec/src/device/xiaomi/components/install.rs)及[消息定义](https://github.com/AstralSightStudios/AstroBox-NG-Module-Pb/blob/624068c2089e40d30069e31a37c9fc19297b5bf4/protos/xiaomi/wear_thirdparty_app.proto)。APK 包含[参考来源](../android/S3-REFERENCES.txt)和 Bouncy Castle 许可。

0.36.0 在两台 Android 16 模拟器之间测试了系统配对、授权、蓝牙传输、逐字节核对、等待回执、取消及成功和失败回执。接收端使用模拟手表协议与合成测试密钥。尚未验证国行 S3 的蓝牙服务、固件安装许可、签名接受情况或与小米运动健康的连接切换。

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
