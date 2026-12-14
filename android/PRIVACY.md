# Seal Note Android 隐私说明

Seal Note 在设备上保存笔记。你可以离线新建、编辑、搜索和导出笔记。连接 Google Drive 是可选操作。

## 本地数据

系统文件夹与 Google Drive 可单独或同时启用。仅 Google Drive 库中的笔记参与 Drive 同步。系统文件夹中的笔记以 Markdown 修订文件保存，应用保留该目录的读写授权。使用 Google Drive 时，应用私有目录会缓存该账号和目录的笔记库快照及待上传内容。Android 新笔记正文使用 AES‑256‑GCM 加密。共享库中已有的明文笔记在设备、云端和导出时均保留明文。应用使用 Android Keystore 保护本机保存的笔记密钥，Android 版的文件备份与迁移依靠「设置 → 加密密钥」和笔记菜单中的导出功能。导出的 .snkey 文件包含原始密钥，请保管好文件及其副本。

## Google Drive 同步

选择连接后，Seal Note 使用 Google Play 服务申请 drive.file 权限，并读取当前 Drive 用户的稳定账号标识和邮箱。应用在本地保存这两项信息，用于显示连接状态，并在每次同步前确认授权的 Drive 账号。授权令牌由 Google Play 服务提供。

笔记修订在设备和用户自己的 Google Drive 中选定的 Seal Note 目录之间直接传输。共享快照包含笔记正文、标题、时间、索引、附件、冲突文件和废纸篓。旧 Android 库单独保存加密修订与密钥指纹。解密在拥有匹配密钥的设备上进行。你可以将导出的 .snkey 导入自己的另一台设备。该文件通过你选择的文件保存位置或传输方式交接。

## 保留和删除

共享库的废纸篓遵循 Apple 端清理规则，历史快照可能被回收。你可以在应用设置中暂停同步，已有本地与云端文件会保留。在 Google 账号的第三方连接设置可以撤销授权。要清除云端副本，请暂停所有设备同步，再在 Google Drive 中删除对应目录。清除应用数据会删除本机密钥、缓存和未上传的修改，系统文件夹中的笔记仍保留。删除之前请备份需要的便签和密钥。

如需反馈，请通过项目的 GitHub Issues 联系维护者。提交问题时，请使用测试内容。 [Seal Note Issues](https://github.com/AaronXu-Lab/SealNote/issues)
