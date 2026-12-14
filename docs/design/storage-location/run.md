# 存储位置 · 2026-12-13

基线 65caf88，含之前已有的未提交改动。首轮采用单一存储位置，后续改为多库并列展示，当前规则见简报，允许首次直接连接 Google Drive 和内部缓存，不做内测旧数据迁移。已授权并实施 Apple 与 Android 客户端改造。[简报和实际差异](brief.md) 记录切换行为与未实现的交互提案。

## 首轮验证（单库）

- Xcode 27.2（未安装 Beta），SealNoteMac 68 项通过，重新启动 Debug 应用。SealNote 在 iPhone 18 Pro 和 iPad Air 11-inch (M4) 模拟器各通过 200 项。iPad 首屏和系统目录选择器已查看。新增测试覆盖未配置拦截、授权书签恢复、移除目录后不回退、活动会话隔离和远程缓存隔离。
- Android 使用 JDK 21。在线 Gradle 仓库解析失败，临时将本机已有 Gradle 缓存按 Maven 布局映射，在离线模式构建 Debug APK 与测试 APK，仓库源配置未更改。15 项单元测试和 2 项 API 36 模拟器测试通过。手动通过系统选择器新建并授权测试目录后，验证新建、预览、搜索、删除、恢复和重启重读。安装包位于 android/app/build/outputs/apk/debug/app-debug.apk。
- Git diff 空白检查通过。工作期间外部提交 9dd7067 包含部分改动，后续修正保留在工作区。

## 待验证

Apple 工程的客户端 ID 未配置。双方均未使用真实 Google 账号验证 OAuth、远程文件夹、撤销授权、断网重连或跨设备同步。按 [Apple 交接说明](../../google-drive-handoff.md) 和 [Android 交接说明](../../../android/HANDOFF.md) 配置 drive.file 后验证。不同平台格式仍隔离。未测试真实 iCloud 云盘。未执行发布或旧数据迁移。

## 多库复测

Xcode 27.2 使用远程 AaronUI 1.5.1 锁文件构建。macOS 69 项、iPhone 18 Pro 和 iPad Air 11-inch (M4) 各 201 项通过。已查看 iPhone 首屏，只有自选文件夹勾选。双目录测试使用临时目录模拟 iCloud 库，覆盖同 ID 分离、编辑、删除、恢复、默认位置持久化及停用后恢复。

Android 离线构建通过，17 项单元测试和 2 项 API 36 模拟器测试通过。未使用真实 iCloud 或 Google Drive 账号验证云端同步。Apple OAuth 客户端 ID 仍为空。
