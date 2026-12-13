# AaronUI 依赖

SealNote 和 SealNoteMac 通过 Swift Package Manager 共用 [AaronUI-SwiftUI](https://github.com/AaronXu-Lab/AaronUI-SwiftUI.git)，精确锁定 1.5.3（`1756ecfafb8bf86c3bc7d428544aa577da075f8a`）。正常构建无需本地组件库。

升级时，在项目根目录将下方版本号替换为已发布的标签，再解析依赖。

```sh
python3 script/aaronui_dependency.py github --version 1.5.3
DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer \
  xcodebuild -resolvePackageDependencies -project SealNote.xcodeproj -scheme SealNote
```

检查工程中的 `exactVersion` 和 `Package.resolved` 中的版本、提交哈希，并构建两个 Scheme。升级时同步更新脚本的默认版本。

如需临时联调，可用 `python3 script/aaronui_dependency.py local --path <本地包目录>` 切换。完成后执行上面的命令恢复远端依赖，确认构建日志中的 AaronUI 来源为 GitHub。
