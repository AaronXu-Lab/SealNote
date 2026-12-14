package com.xuweinan.sealnote.android.ui

import android.os.Build
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import lab.aaron.ui.AaronTheme
import com.xuweinan.sealnote.android.R

internal enum class AppTheme(val title: Int, val swatch: Color, val ink: Color, val soft: Color, val night: Color) {
    PINK(R.string.pink, Color(0xFFFF94C5), Color(0xFF8F2D5A), Color(0xFFFFE8F3), Color(0xFFFF94C5)),
    CYAN(R.string.cyan, Color(0xFF14C8D8), Color(0xFF246A73), Color(0xFFE3FAFC), Color(0xFF33D2E3)),
    GREEN(R.string.green, Color(0xFF30CF79), Color(0xFF397354), Color(0xFFE6F9EF), Color(0xFF86DEAE)),
}

@Composable
internal fun SealTheme(theme: AppTheme, content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    val accent = if (dark) theme.night else theme.ink
    val colors = if (dark) darkColorScheme(
        primary = accent, onPrimary = Color(0xFF18181A),
        primaryContainer = theme.night.copy(alpha = .22f), onPrimaryContainer = theme.soft,
        background = Color(0xFF111113), surface = Color(0xFF1C1C1E),
        onSurface = Color(0xFFF4F4F5), onSurfaceVariant = Color(0xFFB4B4BA),
        outlineVariant = Color(0xFF38383A),
    ) else lightColorScheme(
        primary = accent, onPrimary = Color.White,
        primaryContainer = theme.soft, onPrimaryContainer = theme.ink,
        background = Color(0xFFF7F7F8), surface = Color.White,
        onSurface = Color(0xFF151516), onSurfaceVariant = Color(0xFF626267),
        outlineVariant = Color(0xFFE4E4E6),
    )
    val type = Typography().run {
        copy(
            headlineMedium = headlineMedium.copy(fontSize = 18.sp, lineHeight = 24.sp, fontWeight = FontWeight.SemiBold),
            titleLarge = titleLarge.copy(fontSize = 17.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold),
            titleMedium = titleMedium.copy(fontWeight = FontWeight.SemiBold),
        )
    }
    val themed: @Composable () -> Unit = { MaterialTheme(colorScheme = colors, typography = type, content = content) }
    if (Build.VERSION.SDK_INT >= 31) {
        val palette = AaronTheme.defaultColors(dark).copy(primary = accent, accent = accent,
            primarySoft = colors.primaryContainer, surface = colors.surface)
        AaronTheme(dark, palette, themed)
    } else themed()
}
