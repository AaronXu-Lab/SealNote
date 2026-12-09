# Seal Note Android 隐私说明

Seal Note 在设备上保存笔记。你可以离线新建、编辑、搜索和导出笔记。连接 Google Drive 是可选操作。

## 本地数据

笔记以 Markdown 文件存储在应用私有目录。正文在写入文件之前使用 AES‑256‑GCM 加密。应用使用 Android Keystore 保护本机保存的笔记密钥，Android 版的文件备份与迁移依靠「设置 → 加密密钥」和笔记菜单中的导出功能。导出的 .snkey 文件包含原始密钥，请保管好文件及其副本。

## Google Drive 同步

选择连接后，Seal Note 使用 Google Play 服务申请 drive.appdata 权限，并读取当前 Drive 用户的稳定账号标识和邮箱。应用在本地保存这两项信息，用于显示连接状态，并在每次同步前确认授权的 Drive 账号。授权令牌由 Google Play 服务提供。

笔记修订在设备和用户自己的 Google Drive 应用专属目录之间直接传输。同步内容包含加密正文、笔记 ID、创建与修改时间、修订 ID 与父修订、密钥指纹及废纸篓状态。解密在拥有匹配密钥的设备上进行。你可以将导出的 .snkey 导入自己的另一台设备。该文件通过你选择的文件保存位置或传输方式交接。

## 保留和删除

废纸篓保留便签和加密修订历史，以支持恢复与解决同步冲突。你可以在应用设置中暂停同步，已有本地与云端文件会保留。在 Google 账号的第三方连接设置可以撤销授权。要清除云端副本，请暂停所有设备同步，再通过 Google Drive 的应用管理删除 Seal Note 的隐藏应用数据。要清除本地副本，请在 Android 系统设置中清除 Seal Note 应用数据。删除之前请备份需要的便签和密钥。

如需反馈，请通过项目的 GitHub Issues 联系维护者。提交问题时，请使用测试内容。 [Seal Note Issues](https://github.com/AaronXu-Lab/SealNote/issues)
