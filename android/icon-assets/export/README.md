# 应用图标资源使用说明

## 基础资源选择规则（AI 与人工均适用）

1. 以使用场景为单位：先查已有场景构图，已有选择优先于尺寸建议。新场景询问典型逻辑显示尺寸；网页填 CSS px，24 CSS px 的 2× 屏仍是 24。默认 ≤32 参考 compact，>32 参考 spacious；项目 `compact_max_size` 和显式场景映射优先。只有 original 时沿用它。缺推荐规格须报告并先取得留白生成授权，不能自动制作。
2. 同一场景的 ICO、ICNS、资源集、响应式宽度、1×/2× 和所有密度始终使用同一构图；只调整输出大小。应用图标、favicon、菜单栏/托盘分别评估，平台安全区缩放在同场景各密度保持一致。
3. 询问是否需要自带底板，选择 background 或 transparent。透明版本直接露出所在区域背景；不要按整页背景代替 Logo 区域的实际背景。
4. 询问该区域一直浅、一直深、还是随界面变化。一直浅选固定 light，一直深选固定 dark。变化时询问用途：网页推荐 adaptive，接入后实际验证 light/dark 和手动主题；设计稿、文档、图片导出、其他或未知用途必须追问**本次实际背景**，再选固定 light/dark。不要求用户判断 CSS 技术条件。
5. 固定文件为 `base/logo-{layout}-{background|transparent}-{light|dark}.svg`；明暗合一为 `base/adaptive/logo-{layout}-{background|transparent}.svg`。不存在的组合不能假定已提供，不得静默拿另一配色或另一构图替代。两种留白完整时为 8 固定 + 4 adaptive；部分资源按实际可用交付。
6. 输出所选文件的绝对路径。可用根目录 `python3 select_logo.py` 引导选择及复制，复制采用排他创建，不覆盖已有文件。脚本只需 Python 标准库。

例如：24 CSS px 导航 Logo 的同一场景在 1× 和 2× 均用 compact；64px 应用图标可用 spacious，ICNS 内 16px 条目仍保持 spacious。白色文档上的透明 Logo 选择 `base/logo-compact-transparent-light.svg`，即使操作系统是深色也不选 dark。手动切换主题的网页可选 adaptive，但需实际验证图标区域背景与颜色响应一致。

adaptive 默认 light，通过 SVG `prefers-color-scheme: dark` 仅切配色。它不能识别实际区域背景，导入工具和静态渲染可能只取默认色。网页接入者应设置合适的宿主 `color-scheme` 并验证目标浏览器；这属于实际集成验证，资源生成不能声称已完成。

## 圆角、轮廓和源文件责任

base 有底 SVG 是满幅不透明直角底板，透明版保留同一主体位置、比例和留白。源文件始终保留，不默认覆盖或归档。普通界面用显示容器的圆角和裁切；仅设 border-radius 而未裁切内容不够。推荐半径取目标项目约定；无约定时可从边长的 1/4 作为可调整建议，例如 16/24/32/48/64 px 对应 4/6/8/12/16 px，不使用专属品牌 token。

```html
<span style="display:inline-block;width:32px;height:32px;border-radius:8px;overflow:hidden">
  <img src="base/logo-compact-background-light.svg" alt="app" style="display:block;width:100%;height:100%">
</span>
```

平台文件可在导出阶段按项目轮廓配置完成圆角；已有圆角不是过期理由。系统或商店负责遮罩的 `.icon`、Apple Touch、Android adaptive、Play Store 不重复烘焙。ICNS/ICO/Linux 轮廓来自明确源和本轮导出配置，不能读取上轮平台产物来推导，因此空目标目录也可重建。

## 本次场景映射

- app: original
- favicon: original
- status: original

本次生成平台：android

## 平台接入方式

- Web：用 `<link rel="icon" type="image/svg+xml" href="web/favicon.svg">`；旧环境用 web/favicon.ico。web/apple-touch-icon.png 用于网页添加主屏幕；web/pwa/manifest.webmanifest 的 icons 合并进现有 manifest 后以 link rel="manifest" 引用，不覆盖产品名称或启动配置。
- iOS/macOS：将 iOS&macOS/app.icon 加入 Xcode / Icon Composer 图标配置；传统 iOS&macOS/app.icns 放应用包 Contents/Resources，以 CFBundleIconFile 引用，或用打包工具对应配置。两格式并存。iOS&macOS/menu-bar/appTemplate.svg、appTemplate.png、appTemplate@2x.png 加载后标为 template image，由系统着色。
- Windows：windows/app.ico 用于 exe、安装器、窗口或快捷方式。按实际托盘背景选择 windows/tray-light.ico / windows/tray-dark.ico，并监听外观变化。
- Linux：linux/app.svg 用于 desktop entry 或对应打包配置；必要时从该 SVG 渲染固定尺寸 PNG，不编辑生成文件后反向继承。
- Android：将 android/res/ 中本次资源合并到应用模块 src/main/res，adaptive XML 引用背景、foreground、monochrome；不要覆盖无关资源。android/play-store-512.png 用于商店提交。

资源生成不修改 HTML、manifest、Xcode、desktop entry、Gradle 或打包配置。只按下列本次平台清单使用；未列平台未在本次生成。实际文件列表以受管清单为准。

# 平台产物与验证契约

- Web：favicon.svg 优先使用对应场景 adaptive；favicon.ico 为固定 light 回退。Touch 180px 使用满幅不透明 light 方图，无预烘焙圆角。PWA 192/512 ordinary 及 512 maskable，manifest 只引用相对图标路径，集成时合并 icons，不覆盖产品字段。
- Apple：`.icon` 与传统 `.icns` 并存。Default/Dark 分别使用真实 light/dark 背景及前景；Tinted 使用透明底不透明白色 Mono。用项目 compose-app-icon 的 validate_icon.py 和 icon-schema.json 实际校验（遵循依赖的 uv 预检）。Icon Composer 可用时以 ictool 真渲染 iOS/macOS 的 Default、Dark、TintedLight/Dark、ClearLight/Dark。不可用时仅允许报告跳过引擎，不能称已验证。渲染图放临时目录。
- ICNS：16/32/128/256/512 点各 1×/2×，最大 1024px，固定 light；同一构图。iconutil 打包后将 16/32px 转成传统 RGB RLE 与独立 Alpha 块规避 ARGB 漂移，再解包核对十张 PNG 的尺寸与 RGBA 字节。缺图、像素不符均失败，不交付临时 iconset。
- 菜单栏：透明底单色 Template SVG 与 16px/32px 1×/2× PNG；Windows 托盘为浅/深背景各自单色 ICO，不缩小全彩 app 图冒充状态图。
- Windows：app.ico 的 16/24/32/48/64/128/256 同一场景构图，托盘另行评估。ICO 不能内部切换主题。
- Linux：app.svg 取本轮显式基础源，按配置导出轮廓，支持时保留主题行为。不能把它作为下一轮生成器的源依赖。
- Android：一套 adaptive resources 和 monochrome，全部密度安全区一致，不复制明暗树。重要可见前景须处于画布直径 2/3 安全圆；PWA maskable 是直径 80% 安全圆。用 Alpha >0 的实际可见前景像素测量可见边界并等比缩放并逐像素复查（包括抗锯齿边缘），不能仅验证缩过的画布。Play Store 512px 为满幅不透明直角 32-bit RGBA PNG，Alpha 通道存在且全 255。

所有 PNG 核对尺寸/Alpha；base 固定与 adaptive 的两种主题用真实 SVG 渲染比较像素。先在临时目录完成生成及全部必要检查，再替换受管文件。引擎渲染检查不等于产品集成；不修改 HTML、Xcode、Gradle 或打包配置。
