# Seal Note for Android

Seal Note 的独立 Android Studio 工程。使用 Kotlin、Jetpack Compose 和 Material 3，最低支持 Android 8.0（API 26）。本地功能可离线使用。Google Drive 同步需要设备安装 Google Play 服务，并为当前应用签名配置 Google OAuth。

## 运行

1. 在 Android Studio 选择 **Open**，打开本仓库的 **android/** 目录。
2. 在 **SDK Manager** 安装 **Android SDK Platform 36**、**Android SDK Build-Tools 35.0.0** 和 **Platform-Tools**。使用 **JDK 17 或 21** 作为 Gradle JDK。
3. 等待 Gradle 同步，选择 **app**，在设备或模拟器上点击 **Run**。联调 Drive 时使用带 **Google Play** 的模拟器镜像或装有 Google Play 服务的真机。

也可以在此目录运行 Gradle Wrapper。Windows 使用 gradlew.bat。

    ./gradlew :app:assembleDebug :app:testDebugUnitTest :app:lintDebug
    ./gradlew :app:connectedDebugAndroidTest
    ./gradlew :app:signingReport

Debug APK 位于 app/build/outputs/apk/debug/app-debug.apk。

## 使用

- 从笔记列表新建或导入 Markdown。编辑器提供编辑和预览，点击「保存」写入设备。搜索会匹配可读取的 Markdown 正文。
- 从笔记右上角菜单移到废纸篓或导出加密 Markdown。在废纸篓打开笔记后可恢复。
- 首次保存会生成一把密钥。请在「设置 → 加密密钥」导出 .snkey 备份。第二台设备同步后，导入匹配的 .snkey 即可解锁笔记。
- Android 与 Apple 版可通过加密 Markdown 和 .snkey 手动交换单篇笔记。导入会创建独立副本。Android Drive 同步使用本工程的修订格式和 OAuth 项目。

## 接入和隐私

- [Google Drive OAuth 与 Google Play 交接手册](HANDOFF.md)
- [Seal Note Android 隐私说明](PRIVACY.md)
