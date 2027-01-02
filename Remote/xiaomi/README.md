# Switchly · Xiaomi Watch S3

面向国行蓝牙版 Xiaomi Watch S3、HyperOS 2.0 和配套的 Android 手机。手表通过小米运动健康与手机 Switchly 通信，沿用手机与 Mac 的配对。建议三端使用同一版本。S3 适配目前为实验性功能，签名、编译产物和模拟通信已验证，尚未验证实体 S3 的安装、授权、手势和蓝牙传输。

[手表 RPK](https://github.com/AntonVanke/Switchly/releases/latest/download/Switchly-S3.rpk) · [手机 APK](https://github.com/AntonVanke/Switchly/releases/latest/download/Switchly.apk) · [Mac DMG](https://github.com/AntonVanke/Switchly/releases/latest/download/Switchly.dmg) · [圆屏设计稿](../../docs/watch-s3/overview.png)

## 安装与连接

1. 在 Android 手机上下载前两个文件。安装或覆盖更新 `Switchly.apk`，保留原有配对。新设备先按[手机配对说明](../android/README.md)连接 Mac，并在小米运动健康中确认手表已连接。
2. 将 `Switchly-S3.rpk` 安装到手表。请按下方可用入口选择一种方式。发布页里的 `Switchly-Watch.apk` 适用于 Android 手表。
3. 确认小米运动健康已连回手表。在手机 Switchly 的「设置 → 设备」中开启「Xiaomi Watch S3」，按提示允许设备管理。手机显示「手机已就绪」后，在手表应用列表打开 Switchly。首次成功收发后，手机显示「已与手表通信」。
4. 首次测试让手机 Switchly 保持在前台。需要手机锁屏后继续使用时，开启「任务提醒与后台连接」，允许通知和后台运行。若蓝牙中断或进程被系统回收，请打开小米运动健康确认已连接，再到 Switchly 点「重试连接手表」。
5. 在 Mac 的「设置 → 手机控制」开启「允许手机操作桌面提问卡片」，检查 macOS 辅助功能权限。提交时保持 Mac 解锁，ChatGPT 打开原任务的第一题。

### 通过小米运动健康安装

小米的[真机调试说明](https://iot.mi.com/vela/quickapp/zh/guide/other/faq.html)使用有调试入口的版本。若能看到「我的 → 关于 → Debug → 第三方应用」，点「Click to input package name」并输入 `com.antonvanke.switchly`，再点「Install third app」，选择 `Switchly-S3.rpk`。

普通版小米运动健康可能没有此入口。仅凭系统版本 2.0 无法确定能否导入本地包。无需为查找入口重置手表或卸载小米运动健康。

### 可选的第三方安装方式

[AstroBox 设备连接文档](https://abox.run/docs/usage/connection)列出了小米 Watch S3。其向导可能要求「连接新手机」，会影响原有连接。先同步手表数据，确认愿意更改连接后再操作。遇到要求清除数据的提示，请先停止。

已连接 AstroBox 时，在手机打开「队列」，点右上角「＋」，选择「快应用」并导入 RPK，按需启动队列。参见[本地资源安装说明](https://abox.run/docs/usage/resource)。安装后断开 AstroBox，恢复小米运动健康与手表的连接。日常通信仍需要小米运动健康与手机 Switchly。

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
Remote/xiaomi/build.sh
node Remote/xiaomi/tools/test-screen.mjs
node Tests/XiaomiWatchChecks.mjs
```

产物为 `dist/Switchly-S3.rpk` 与 `dist/Switchly.apk`。跨端测试加载 RPK 内的真实页面代码，使用 Java 分片和手机端通信逻辑，模拟小米互联及 Mac 回执。安装好 `Remote/web` 的 npm 依赖后，用 `node Tests/XiaomiPhoneChecks.mjs /path/to/Electron` 测试手机消息端口和接手确认。
