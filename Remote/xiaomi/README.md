# Switchly · Xiaomi Watch S3

面向国行蓝牙版 Xiaomi Watch S3、HyperOS 2.0 和配套的 Android 手机。手表通过小米运动健康与手机 Switchly 通信，沿用手机与 Mac 的配对。建议三端使用同一版本。S3 适配目前为实验性功能，签名、编译产物和模拟通信已验证，尚未验证实体 S3 的安装、授权、手势和蓝牙传输。

[手表 RPK](https://github.com/AntonVanke/Switchly/releases/latest/download/Switchly-S3.rpk) · [手机 APK](https://github.com/AntonVanke/Switchly/releases/latest/download/Switchly.apk) · [Mac DMG](https://github.com/AntonVanke/Switchly/releases/latest/download/Switchly.dmg) · [圆屏设计稿](../../docs/watch-s3/overview.png)

## 安装与连接

从 0.35.1 起，只需下载 [Switchly.apk](https://github.com/AntonVanke/Switchly/releases/latest/download/Switchly.apk)。手机端内置同版本签名的 `Switchly-S3.rpk`。覆盖安装可保留原有配对。发布页里的 `Switchly-Watch.apk` 供 Android 手表使用。

1. 在手机 Switchly 的「设置 → 设备」中点「安装到手表」。尚未配对 Mac 时，首页也有同名入口。
2. 首次使用点「获取 AstroBox」，按[安装说明](https://abox.run/docs/usage/install)准备 Android 版 AstroBox。先同步手表数据，再按[设备连接说明](https://abox.run/docs/usage/connection)连接 S3。「连接新手机」可能影响原有连接，若提示清除数据请先停止。
3. 回到 Switchly，点「通过 AstroBox 安装」。手机直接把内置手表包交给 AstroBox，按提示完成推送。若提示没有连接设备，先在 AstroBox 确认连接，再返回 Switchly 重试。关闭自动安装时需在队列内点开始。
4. 安装结束后，断开 AstroBox 并恢复小米运动健康与手表的连接。在 Switchly 配对 Mac 后，点「开启手表连接并检测」或「检查安装状态」，按提示允许设备管理。检测到已安装后可点「在手表上打开」。小米 SDK 只报告配套应用是否存在，覆盖更新结果以安装工具为准。
5. 首次使用让手机 Switchly 保持在前台。首次成功收发后，手机显示「已与手表通信」。如需手机锁屏后继续使用，开启「任务提醒与后台连接」，允许通知和后台运行。在 Mac 的「设置 → 手机控制」中开启「允许手机操作桌面提问卡片」，检查辅助功能权限。

[小米公开 SDK](https://iot.mi.com/vela/quickapp/zh/features/network/interconnect.html)支持查询安装状态和启动表端应用，未提供普通版小米运动健康直接安装本地 RPK 的接口。手机只向 AstroBox 临时授予内置 RPK 的读取权限。已在 Android 16 模拟器上验证 [AstroBox 2.3.0](https://github.com/AstralSightStudios/AstroBox-NG/releases/tag/v2.3.0) 收到安装请求并提示未连接设备。另用独立测试接收器核对了实际读取的字节和权限。

### 手动安装

在「安装到手表」页面点「保存 RPK 到手机」，可选用以下方式导入。

- 在已连接的 AstroBox 打开「队列」，点右上角「＋」，选择「快应用」并导入文件。参见[本地资源安装说明](https://abox.run/docs/usage/resource)。
- 如果小米运动健康有「我的 → 关于 → Debug → 第三方应用」，输入 `com.antonvanke.switchly`，点「Install third app」并选择刚保存的文件。小米的[真机调试说明](https://iot.mi.com/vela/quickapp/zh/guide/other/faq.html)采用带调试入口的版本，普通版可能没有该入口。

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
