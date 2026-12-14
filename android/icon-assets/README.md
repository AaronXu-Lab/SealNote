# Seal Note Android 图标

源图为 [iOS 透明图层](../../SealNote/Icon.icon/Assets/LOGO%201%202.png)。按 500 × 500 画布重绘 [source-vector.svg](source-vector.svg)，第二轮修正了尾鳍、胡须、信封角度和锁孔。保留原始构图，未新增 compact 或 spacious。明暗配色参照 Icon Composer 渲染，Android 由浅粉渐变切换为近黑渐变，不含 Apple 玻璃材质。单色图标使用 [mono.svg](mono.svg) 的镂空五官、信封和锁。

[生成资源](export/README.md) 包含 [四个固定版本和两个自适应版本](export/base/README.md)、[选择器](export/select_logo.py) 和 [Play 商店图标](export/android/play-store-512.png)。生成器默认的单色输出仅保留外轮廓。应用实际使用下列资源，避免直接覆盖为通用导出。

- [自适应图标](../app/src/main/res/drawable-anydpi-v26/seal_note.xml) 复用原有资源名，系统负责裁切。保留原来的 PNG。
- [彩色前景](../app/src/main/res/drawable/seal_foreground.xml) 和 [主题图标](../app/src/main/res/drawable/seal_monochrome.xml) 共用 0.61 的安全区缩放。修改原图时同步更新路径。
- [底板](../app/src/main/res/drawable/seal_plate.xml) 和前景共享 [日间](../app/src/main/res/values/seal_colors.xml) 与 [夜间](../app/src/main/res/values-night/seal_colors.xml) 色表。桌面可能缓存上一次的图标。系统主题图标由启动器着色。

LauncherIconTest 在明暗模式下检查背景颜色及五种密度的彩色和单色前景逐像素安全圆。模拟器检查时使用 Pixel 启动器。
