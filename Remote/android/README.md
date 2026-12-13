# Switchly Android

在 Android 9 或更新系统上安装 `Switchly.apk`，将 Android System WebView 更新到可用的最新版本。在 Mac 的「设置 → 手机控制」点「添加设备」，打开 App 点「扫码配对」或粘贴完整配对链接。核对中继域名后连接。首次打开时会申请扫码所需的相机权限。跳过后仍可粘贴链接，之后可在「设置 → 相机权限」中开启。附件通过系统文件选择器读取。

APK 内置 `Remote/web`，配对页离线可用。应用按中继域名隔离配对密钥，使用 Web Crypto 和 IndexedDB 存储。原生层保存中继域名、权限提示状态和版本检查结果。网络恢复或返回前台时会检查连接。

App 在本机加密保存未发消息、附件、近期对话、活动和看过的图片。网络恢复时合并新的消息和已有历史，离线时可打开已缓存的旧对话。覆盖安装可保留配对和草稿。点「设置 → 清理图片缓存」只清理图片，解除配对会同时清除草稿和附件。

## 任务提醒

在「设置 → 任务提醒与后台连接」打开开关，按提示允许通知。启用后会显示常驻通知。当任务等待回答、等待确认、完成、失败或暂停时，点提醒可以回到对应对话。强行停止 App 或系统终止后台服务会中断提醒。

折叠屏展开时，对话列表与内容可以并排显示。点侧栏按钮收起或展开，折叠时回到单栏。内屏的账号列表和额度详情并排显示，折叠后保留当前选择。设置页也会随可用宽度自动分栏。[查看折叠屏与手机界面](../../docs/screenshots/README.md)

## 截图与选图

Android 14 及以上在 Switchly 的对话页按系统截图键，可点右下角的缩略图编辑当前对话画面。点「加入草稿」保留结果，点 × 或等待 14 秒可忽略。其他应用的截图可从相册选择。

点「＋ → 照片或拍摄」打开相册。Android 13 及以上首次打开会请求照片权限。可在 Android 14 及以上仅开放选中的照片，也可以直接用系统选择器。点照片预览，点右上角的圆圈多选。「原图」保留选中图片的原始文件。点「编辑 → 文字」可输入、变更颜色、调整字号和拖动文字。上传按块传输，容量取决于设备可用空间和模型。

## 检查更新

从 v0.25.0 起，应用回到前台时会检查距上次成功查询是否已过 12 小时。发现新版后，设置图标会出现圆点。也可在配对页或「设置 → 检查更新」手动检查，无需 Mac 在线。从 v0.27.0 起，点「更新到」会在 App 内下载 GitHub 正式版的 `Switchly.apk`，校验后自动打开 Android 安装界面。若系统要求，允许 Switchly 安装应用并确认更新。

## 构建

使用 JDK 21、Android SDK Platform 36、Build Tools 36.0.0、Node.js 24、npm、OpenSSL、curl、shasum 和 zip。设置 `ANDROID_HOME` 指向 SDK 目录，确保 `java`、`javac` 和 `keytool` 在 PATH 中。在仓库根目录执行以下命令。

```sh
Remote/android/build.sh --init-signing-key
Remote/android/build.sh
```

第一条只在首次生成自己的签名密钥时执行。默认签名目录是 `~/Library/Application Support/Switchly/Signing/Android/`，也可将 `SWITCHLY_SIGNING_DIR` 设为仓库外的绝对路径。请安全备份该目录内的 `Switchly.p12` 与 `store.pass`，覆盖安装必须沿用原签名。

构建脚本在独立目录编译前端，校验 ZXing Core 3.5.4、运行配对链接测试并验证 APK 签名。产物为 `dist/Switchly.apk`。已完成同一版本网页构建时可用 `Remote/android/build.sh --web-dist` 复用 `Remote/web/dist` 和已安装的前端依赖。
