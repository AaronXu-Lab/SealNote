# Seal Note for Android

Seal Note 的独立 Android Studio 工程。使用 Kotlin、Jetpack Compose 和 Material 3，最低支持 Android 8.0（API 26）。本地功能可离线使用。Google Drive 同步需要设备安装 Google Play 服务，并为当前应用签名配置 Google OAuth。

Android 12 及以上使用随工程保存的 AaronUI Android 组件（app/libs/aaronui-release.aar，来自 AaronUI-Android 的 2026-12-13 本地 Release 构建），早期系统使用 Material 控件。

## 运行

1. 在 Android Studio 选择 **Open**，打开本仓库的 **android/** 目录。
2. 在 **SDK Manager** 安装 **Android SDK Platform 37.0**、**Android SDK Build-Tools 36.0.0** 和 **Platform-Tools**。使用 **JDK 17 或 21** 作为 Gradle JDK。
3. 等待 Gradle 同步，选择 **app**，在设备或模拟器上点击 **Run**。联调 Drive 时使用带 **Google Play** 的模拟器镜像或装有 Google Play 服务的真机。

也可以在此目录运行 Gradle Wrapper。Windows 使用 gradlew.bat。

    ./gradlew :app:assembleDebug :app:testDebugUnitTest :app:lintDebug
    ./gradlew :app:connectedDebugAndroidTest
    ./gradlew :app:signingReport

Debug APK 位于 app/build/outputs/apk/debug/app-debug.apk。

## 使用

- 首次启动选择一个空文件夹或已有的 Android 笔记目录，也可以直接连接 Google Drive 打开 macOS 默认笔记库。两者可同时启用，列表标明来源。设置中的默认保存位置只影响新笔记。
- 从笔记列表右上角新建，或从设置导入 Markdown。新建时自动聚焦，停笔约 0.5 秒后保存。关闭编辑器和切到后台也会触发保存。可在设置中调整字号、行高，以及最近任务是否隐藏笔记。搜索会匹配可读取的标题和 Markdown 正文。
- 从卡片或编辑器的菜单删除笔记，确认后移入回收站。可从回收站直接恢复。编辑器支持复制正文和导出已保存的 Markdown（保留原加密状态）。
- 首次保存会生成一把密钥。请在「设置 → 加密密钥」导出 .snkey 备份。第二台设备同步后，导入匹配的 .snkey 即可解锁笔记。
- 使用同一个 Google 账号和 Google Cloud 项目。Android 自动打开 Mac 标记的默认库，iOS 请选择同一目录。Mac 提示有新版本时，重新打开应用下载。旧 Android 库为空时自动切换，非空时保留原库，在设置中点 Google Drive 旁的「更改」可切换。切换不会合并旧库。需要迁移的笔记可导出 Markdown 并在目标库导入。

## 接入和隐私

- [Google Drive OAuth 与 Google Play 交接手册](HANDOFF.md)
- [Seal Note Android 隐私说明](PRIVACY.md)
