# Seal Note Android 接入交接

本地笔记可直接使用。需要 Google Drive 同步时，在你的 Google Cloud 项目里登记 Android 包名与 APK 签名指纹，然后在 App 设置里授权。当前实现采用 Google Identity Services 的 AuthorizationClient 和 Drive API v3，授权流程已写在应用中。

## 一、准备安装包和签名指纹

用 Android Studio 打开 **android/** 并运行 **app**。如需命令行构建，在 **android/** 下运行以下命令。

    ./gradlew :app:assembleDebug :app:signingReport

| Google Cloud 表单字段 | 填入值 |
| --- | --- |
| Application type | Android |
| Package name | com.xuweinan.sealnote.android |
| SHA‑1 certificate fingerprint | 当前安装包签名证书的 SHA‑1 |
| API | Google Drive API |
| Scope | https://www.googleapis.com/auth/drive.file |

本地构建用 signingReport 中 **Variant: debug** 的 **SHA1**。使用交付的 APK 时，直接从 APK 读取证书，以实际安装包的指纹为准。

    "$ANDROID_HOME/build-tools/35.0.0/apksigner" verify --print-certs app/build/outputs/apk/debug/app-debug.apk

使用两台设备时，给两台安装同一 APK 最省事。如果分别在两台电脑构建，debug.keystore 可能不同。为每个实际的「包名 + SHA‑1」组合在**同一 Google Cloud 项目**里创建独立的 Android Client。OAuth 页面只填 SHA‑1，把签名文件和密码留在本地。[Android 授权与客户端设置](https://developer.android.com/identity/authorization)

## 二、配置 Google Cloud OAuth

1. 用你的 Google 账号进入 Google Cloud Console，创建或选择一个由你管理的项目。建议为 Seal Note 选定长期使用的项目，以便后续调试构建与正式版使用同一应用数据空间。[Google Cloud 项目](https://console.cloud.google.com/cloud-resource-manager)
2. 确认控制台顶部选中该项目，搜索 **Google Drive API** 并点击 **Enable**。[Google Drive API](https://console.cloud.google.com/apis/library/drive.googleapis.com)
3. 打开 **Google Auth Platform → Branding → Get started**。应用名用 **Seal Note**，填你的用户支持邮箱与开发者联系邮箱。使用个人 Gmail 时，**Audience** 选 **External**，暂留 **Testing**。在 **Audience → Test users** 添加将用于两台 Android 设备的 Google 账号。[配置授权同意页](https://developers.google.com/workspace/guides/configure-oauth-consent)
4. 在 **Data Access → Add or remove scopes** 添加 https://www.googleapis.com/auth/drive.file。应用通过目录标记查找 Mac 默认库，已有的 Android 旧库仍可选择。[Drive 权限表](https://developers.google.com/workspace/drive/api/guides/api-specific-auth)
5. 在 **Clients → Create client** 选择 **Android**，输入第一节的包名和 SHA‑1。保存后，在模拟器或真机打开 **Seal Note → 设置 → 连接 Google Drive**，选择已加入测试名单的账号并同意应用数据权限。Google Play 服务根据安装包的包名和签名定位凭据。此实现无需把 Client ID 填入 Android 源码，也无需 Web Client、Client Secret、重定向地址或 google-services.json。[Android 授权请求](https://developer.android.com/identity/authorization)

首次连接会将本地保险库与授权的 Drive 账号绑定。建议先用测试账号和测试便签走通下列流程。「暂停同步」保留本地便签、Drive 数据与原账号绑定。若要测试另一个账号，使用新的模拟器或独立 Android 用户环境。

## 三、双设备验收

两台设备安装同一开发 APK，使用同一测试 Google 账号。测试前确认设备连网，且应用设置中的账号正确。

| 场景 | 操作和预期结果 |
| --- | --- |
| 首次上传及拉取 | 在 A 连接 Drive 并将其设为默认位置，新建一篇笔记并保存，点「立即同步」。B 连接同一账号并同步，应出现一篇锁定笔记。Drive 目录中应能看到 .snvault 文件。 |
| 解锁及双向更新 | 在 A 的「设置 → 加密密钥」导出 .snkey，通过你控制的渠道转到 B，并在 B 导入。打开该笔记，应看到 A 的正文。在 B 修改并保存，再同步 A，确认 A 看到改动。 |
| 离线补传 | 在 B 断网修改笔记并保存，退出后重开确认本地内容仍在。恢复网络后手动同步，或等待系统安排后台任务。在 A 同步并核对内容。 |
| 并发编辑 | 先让 A、B 同步同一版本，再断网各自修改并保存。两台恢复网络后分别同步，再在 A 同步一次。共享库应停止覆盖并提示冲突。先备份各端的独立修改。 |
| 废纸篓 | 在 A 将笔记移到废纸篓。在 B 同步后应移出笔记列表。用 B 恢复，再同步 A，确认笔记重新出现在两边。 |
| 账号及授权 | 暂停同步后确认本地笔记可读。尝试用已登录的原账号恢复。在 Google 账号的第三方连接页面撤销应用授权，确认 App 可提示重新授权，且本地笔记仍在。可用另一账号和全新模拟器验证，新账号不会读到原账号的笔记。 |
| 重新安装前的备份 | 保存导出的 .snkey 和至少一份加密 Markdown 到受控位置。在一台独立测试设备上安装、同步并导入密钥，确认可恢复内容。 |

本地单元测试会模拟 Drive HTTP 请求、上传应答丢失、账号不匹配和并发冲突。Android 仪器测试覆盖离线界面和 Android Keystore 持久化。真实 Google 账号授权、Drive 云端往返和后台调度时机由上述清单验收。

## 四、常见问题

| 现象 | 检查 |
| --- | --- |
| 连接按钮提示 Google Play 服务 | 使用 Device Manager 中标注 **Google Play** 的镜像，或检查真机 Google Play 服务版本及账号是否已添加。 |
| 授权报错，含 DEVELOPER_ERROR | 重新从当前安装的 APK 查证书 SHA‑1，核对包名和 Cloud 项目中的 Android Client，检查是否装了不同签名的构建。 |
| 同意页提示 access_denied 或提示测试用户 | 核对当前设备选中的账号是否在同一 Cloud 项目的 **Audience → Test users** 名单，使用 Workspace 账号时也检查组织策略。 |
| 同意后同步失败 | 核对 **Google Drive API** 是否已在对应 Client 的项目启用，确认 scope、网络和 Drive 剩余空间，随后重试。 |
| 云端显示为空 | 确认两端账号一致、Android Clients 同属一个 Cloud 项目。检查是否选择了同一个默认库，同名目录可能有不同 ID。 |
| 笔记显示锁定 | 在能读到该笔记的设备导出对应 .snkey，导入当前设备。不同设备在同步前各自写过笔记时，可能有多把密钥，逐一备份和导入。 |
| 需要彻底清理测试数据 | 先保留要保留的文件和密钥，暂停所有测试设备的同步，再在 Drive 中删除对应测试目录。如果旧设备保留本地修订并重新同步，它们会再次上传。 |

## 五、可选的 Google Play 发布

Google Cloud OAuth 配置用于开发和测试。计划上架时，再用你的账号进入 Play Console，按账号类型完成注册、付款和身份验证，创建 Seal Note 应用。[注册 Play Console 开发者账号](https://support.google.com/googleplay/android-developer/answer/6112435)

1. 在 Android Studio 选择 **Build → Generate Signed App Bundle or APK → Android App Bundle**，创建并保管 upload key，生成签名 AAB。先上传到内部测试轨道并设置 **Play App Signing**。同时核对 Play Console 届时的目标 API 要求。[应用签名](https://developer.android.com/studio/publish/app-signing)
2. 在 Play Console 的 **App integrity / Play App Signing** 复制实际分发 APK 使用的 **App signing key certificate SHA‑1**，回到前面同一个 Cloud 项目新增 Android Client。对不同分发签名分别登记指纹。在通过 Play 安装的构建中重跑双设备验收。[Play App Signing 证书](https://support.google.com/googleplay/android-developer/answer/9842756)
3. 准备商店资料、Data safety 声明及公开隐私政策。可把本目录的 Android 隐私说明作为内容基础，发布到你控制的 HTTPS 域名，并在 Google Auth Platform 的 **Branding** 和 Play Console 填入链接。把 OAuth 应用发布到 **In production** 前，按 Google 控制台提示完成品牌或域名验证。[OAuth 验证要求](https://support.google.com/cloud/answer/13464321) [Google API 用户数据政策](https://developers.google.com/terms/api-services-user-data-policy)
4. 符合新个人账号条件时，按 Play Console 的生产访问流程完成封闭测试。Google 对适用账号规定至少 12 名测试者连续加入 14 天，再申请生产访问。[个人账号测试要求](https://support.google.com/googleplay/android-developer/answer/14151465)

## 实现边界

- 与 macOS 共用同一 Google Cloud 项目，使用 drive.file 和 sealnoteDefault=apple-v1 标记。iOS 手动选择同一目录。仅打开默认库时才在目录缺失的情况下创建。旧版 Android 目录按原协议单独保留。
- 共享库按 macOS 的二进制 plist、SHA-256 摘要和 .snvault / .snrev 历史链传输，大小上限 64 MiB。Android 保留附件和冲突文件，暂不提供附件编辑。Mac 端负责回收历史快照。检测到缺失历史、分支或两端同时修改时停止写入，不自动合并。
- 启动、保存和手动触发会安排同步，WorkManager 也会在联网时周期运行。Mac 提示有新版本时重新启动以下载。
- 已有明文保持明文，Android 新笔记默认加密。导入匹配的 .snkey 可解锁。密钥不写入共享快照。
