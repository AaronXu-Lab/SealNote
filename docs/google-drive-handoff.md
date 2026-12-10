# Google Drive 与 OAuth 交接

Seal Note 的 iOS、iPadOS 和 macOS 版本使用原生 Google Sign-In 与 Drive API v3。每个 Google 账号对应一个独立的笔记库。Drive 端使用应用专用的 `appDataFolder`，普通 Drive 文件列表中看不到这个笔记库。首次连接和切回原笔记库都在应用下次启动时生效。iPhone 或 iPad 上可从应用切换器关闭 Seal Note，再重新打开。原来的 iCloud 或本机笔记仍可通过「切回原笔记库」访问。

## 申请 Google Cloud 环境

1. 在 [Google Cloud Console](https://console.cloud.google.com/) 创建项目。在同一项目中启用 [Google Drive API](https://console.cloud.google.com/apis/library/drive.googleapis.com)，让两端访问同一个应用数据空间。
2. 打开 [Google Auth Platform](https://console.cloud.google.com/auth/overview)。在 **Branding** 填写应用名称 `Seal Note`、用户支持邮箱和开发联系人。在 **Audience** 选择 **External → Testing**，把用于两端联调的 Google 账号加入 **Test users**。Testing 模式下，Drive 授权及由此获得的 refresh token 通常在 7 天后到期，届时在应用内点「重新连接」。[Google Audience 文档](https://support.google.com/cloud/answer/15549945)
3. 在 **Data Access** 添加 `https://www.googleapis.com/auth/drive.appdata`。这是应用专用数据权限，Google 将其归为非敏感 scope。[Drive scope 文档](https://developers.google.com/workspace/drive/api/guides/appdata)
4. 在 **Clients** 创建两个 OAuth 客户端。按 Google 原生 SDK 的要求，两个客户端的 **Application type 都选 iOS**。分别记录 **Client ID** 和 **iOS URL scheme**。[Google Sign-In 配置文档](https://developers.google.com/identity/sign-in/ios/start-integrating)

| Xcode Target / Scheme | 客户端建议名称 | Bundle ID |
| --- | --- | --- |
| `SealNote`（iOS / iPadOS） | Seal Note iOS | `com.xuweinan.sealnotes` |
| `SealNoteMac`（macOS） | Seal Note macOS | `com.xuweinan.sealnote` |

如果 Bundle ID 用了本地覆盖，按目标 App 实际构建出的 `CFBundleIdentifier` 注册客户端。原生流程所需的交接材料是两组 Client ID 和对应回调 scheme。

## 把客户端填入工程

在 [project.pbxproj](../SealNote.xcodeproj/project.pbxproj) 中找到两个 App Target 各自的 Debug / Release build settings，填入对应客户端的值。保留测试和 CLI Target 的配置。

| Build setting | 对应值 |
| --- | --- |
| `SEALNOTE_GOOGLE_CLIENT_ID` | 例如 `123456789-example.apps.googleusercontent.com` |
| `SEALNOTE_GOOGLE_REVERSED_CLIENT_ID` | 例如 `com.googleusercontent.apps.123456789-example` |

也可以临时给单次 `xcodebuild` 传入上述两个变量。两个 Target 分开构建，分别传对应的客户端。两份 App Info.plist 会把变量展开成 `GIDClientID` 和 `CFBundleURLSchemes`。默认 Client ID 为空，界面显示「此版本尚未配置 Google OAuth」。

在 Apple 签名环境中进行真实联调。macOS Target 已声明 `$(AppIdentifierPrefix)$(CFBundleIdentifier)` Keychain access group，系统钥匙串由 SDK 管理登录凭据。项目默认生成的未签名 macOS DMG 适合构建分发检查，Google 登录和重启后的登录恢复以 Apple 签名构建的测试结果为准。[签名要求](https://developers.google.com/identity/sign-in/ios/start-integrating#signing-your-application)

## 双端验收

1. 用签名构建打开 macOS「设置 → 通用 → 存储」。点「连接 Google Drive」，选测试账号并同意权限，退出并重新打开 Seal Note。
2. 在 macOS 创建一条含图片附件的明文笔记、一条加密笔记和一条移到回收站的笔记。在存储设置点「立即同步」，确认显示「已与 Google Drive 同步」。
3. 在 iPhone 或 iPad 打开「设置 → 数据 → Google Drive」，用同一测试账号连接并重新打开应用。验证 Markdown、附件、回收站及加密笔记的锁定状态。当前移动端的密钥操作入口已暂停。需要验证解锁时，在 Mac 用原有流程导入对应的 `.snkey`。
4. 在移动端修改明文笔记并同步。在 macOS 点「立即同步」，确认收到重启提示，重新打开后检查正文。用另一个账号测试隔离，再测试切回原笔记库。
5. 已成功载入过笔记库后，断网编辑并重启，检查缓存可读可写。恢复网络后检查自动同步，或点「立即同步」。也测试 Google 账号撤销应用授权后的「重新连接」。
6. 用两台设备离线编辑同一基线，让第一台先同步，再让第二台联网。确认第二台显示冲突，且两端各自的编辑仍在。建议用测试笔记执行这一项。

## 同步行为与排查

- 已打开的笔记库在检测到本机更改或网络恢复后，约 30 秒尝试同步，也可以立即手动触发。其他设备的更新在下次启动时应用，编辑中的窗口使用当前磁盘版本。
- Drive 保存当前快照和轻量历史记录。本机更改和云端各自前进时，同步暂停，保留缓存和云端版本。这一版需要人工处理分叉。macOS 缓存位于应用容器的 Application Support 下，子路径为 `SealNote/GoogleDrive/<账号 ID 的 SHA-256>/Vault`。排查时先完整复制相关设备的缓存目录及同级 `sync.json`。
- 每份快照上限为 64 MiB。快照由原始 Markdown、附件、回收站及索引组成。明文笔记在云端仍是明文，加密正文和加密附件保留原有密文格式。密钥文件和 OAuth 凭据各自留在原有系统存储位置。
- 无法显示授权页面时，检查真实 Bundle ID、客户端类型和反向 scheme。收到 HTTP 403 时，检查 Drive API、Data Access、Audience 和测试账号。两个平台登录成功但看不到对方笔记时，核对两个客户端是否属于同一个 Google Cloud 项目、使用同一个 Google 账号，以及发送端是否已完成同步。
- 客户端实现位于 `GoogleDriveSyncStore.swift`，Drive HTTP 接口和快照读取、校验、安装位于 `SealNote/Storage/GoogleDrive/`。签名环境到位后按上面的步骤联调实际 Google OAuth 和 Drive 环境。
