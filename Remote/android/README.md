# Switchly Android

在 Android 9 或更新系统上安装 `Switchly.apk`，将 Android System WebView 更新到可用的最新版本。在 Mac 的「设置 → 手机控制」生成配对码，打开 App 点「扫码配对」或粘贴完整配对链接。核对中继域名后连接。仅扫码时需要相机权限，附件通过系统文件选择器读取。

APK 内置 `Remote/web`，配对页离线可用。应用按中继域名隔离配对密钥，使用 Web Crypto 和 IndexedDB 存储。原生层只保存中继域名。网络恢复或返回前台时会检查连接。更新手机界面时需重新安装新版本 APK。

## 构建

使用 JDK 21、Android SDK Platform 36、Build Tools 36.0.0、Node.js 24、npm、OpenSSL、curl、shasum 和 zip。设置 `ANDROID_HOME` 指向 SDK 目录，确保 `java`、`javac` 和 `keytool` 在 PATH 中。在仓库根目录执行以下命令。

```sh
Remote/android/build.sh --init-signing-key
Remote/android/build.sh
```

第一条只在首次生成自己的签名密钥时执行。默认签名目录是 `~/Library/Application Support/Switchly/Signing/Android/`，也可将 `SWITCHLY_SIGNING_DIR` 设为仓库外的绝对路径。请安全备份该目录内的 `Switchly.p12` 与 `store.pass`，覆盖安装必须沿用原签名。

构建脚本在独立目录编译前端，校验 ZXing Core 3.5.4、运行配对链接测试并验证 APK 签名。产物为 `dist/Switchly.apk`。已完成同一版本网页构建时可用 `Remote/android/build.sh --web-dist` 复用 `Remote/web/dist` 和已安装的前端依赖。
