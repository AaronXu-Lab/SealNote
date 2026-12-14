#if os(macOS)
import AaronUI
import SwiftUI

enum MacAaronUITheme {
    @MainActor static func apply(_ theme: AppTheme) {
        apply(theme, increasedContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    }

    @MainActor static func apply(_ theme: AppTheme, increasedContrast: Bool) {
        // 大面积表面沿用中性灰，主题色只覆盖交互和强调色。
        func tone(_ pink: UInt32, _ cyan: UInt32, _ green: UInt32) -> Color {
            switch theme {
            case .pink: Color(hex: pink)
            case .cyan: Color(hex: cyan)
            case .green: Color(hex: green)
            }
        }

        func roles(primary: Color, ink: Color, accent: Color) -> [AUIColorRole: Color] {
            [
                .primary: primary, .primaryInk: ink,
                .accent: accent,
                .lineSelected: primary, .focusBorder: accent
            ]
        }

        let colors = AUIColorTheme(
            light: roles(
                primary: tone(0x934564, 0x326673, 0x39684F),
                ink: tone(0x74354E, 0x244F5A, 0x2A513D),
                accent: tone(0xA34970, 0x336F7F, 0x407456)
            ),
            dark: roles(
                primary: tone(0xD593AD, 0x86B7C3, 0x91BCA3),
                ink: tone(0xE7B7CB, 0xACD0D9, 0xB1D3BF),
                accent: tone(0xDFA1BC, 0x96C4D0, 0x9EC9B1)
            )
        )
        // 显式保留灰阶文字，避免 AaronUI 将正文和标题回退到品牌色。
        let neutral = AUIColorTheme.preset(.gray)
        var palette = AUIColorTheme.preset(.gray, overrides: colors)
        palette.light[.onSurface] = neutral.light[.primary]
        palette.light[.onSurfaceStrong] = neutral.light[.primaryInk]
        palette.dark[.onSurface] = neutral.dark[.primary]
        palette.dark[.onSurfaceStrong] = neutral.dark[.primaryInk]
        // 使用不透明的中性色，避免不同窗口底色改变控件对比度。
        palette.light[.primarySoft] = neutral.light[.surfaceSubtle]
        palette.dark[.primarySoft] = neutral.dark[.surfaceSubtle]
        palette.light[.accentSubtle] = neutral.light[.surfaceControl]
        palette.dark[.accentSubtle] = neutral.dark[.surfaceControl]
        // 未选中控件的描边在禁用后仍可辨认，悬停时继续使用 onSurfaceFaint。
        palette.light[.lineControl] = Color(hex: 0x949494)
        palette.dark[.lineControl] = Color(hex: 0x888888)
        // 普通外观跟随 AaronUI 灰阶预设，增强对比度时才加强轨道边界。
        if increasedContrast {
            palette.light[.surfaceTrack] = Color(hex: 0x909090)
            palette.dark[.surfaceTrack] = Color(hex: 0x747474)
        }
        palette.dark[.switchThumbSelected] = neutral.dark[.onSolid]
        _ = palette.apply()
    }
}
#endif
