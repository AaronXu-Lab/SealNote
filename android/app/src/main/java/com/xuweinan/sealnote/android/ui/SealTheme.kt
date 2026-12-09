package com.xuweinan.sealnote.android.ui

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight

private val lightColors = lightColorScheme(
    primary = Color(0xFF21634C),
    onPrimary = Color.White,
    primaryContainer = Color(0xFFCFEBDA),
    onPrimaryContainer = Color(0xFF103D2D),
    secondary = Color(0xFF4C6356),
    onSecondary = Color.White,
    secondaryContainer = Color(0xFFDCEADF),
    onSecondaryContainer = Color(0xFF253C30),
    background = Color(0xFFF7F8F3),
    surface = Color(0xFFFCFCF8),
    surfaceContainer = Color(0xFFEDF0E8),
    surfaceContainerHigh = Color(0xFFE6EBE3),
    onSurface = Color(0xFF18221C),
    onSurfaceVariant = Color(0xFF47564D),
    outline = Color(0xFF7A887E),
    outlineVariant = Color(0xFFCBD5CC),
)

private val darkColors = darkColorScheme(
    primary = Color(0xFF9ED8BA),
    onPrimary = Color(0xFF0D3829),
    primaryContainer = Color(0xFF254C3D),
    onPrimaryContainer = Color(0xFFBEE8D1),
    secondary = Color(0xFFB2CCBD),
    onSecondary = Color(0xFF20372B),
    secondaryContainer = Color(0xFF30463A),
    onSecondaryContainer = Color(0xFFCFEBDA),
    background = Color(0xFF131A16),
    surface = Color(0xFF19221C),
    surfaceContainer = Color(0xFF222D26),
    surfaceContainerHigh = Color(0xFF29362D),
    onSurface = Color(0xFFE4EBE3),
    onSurfaceVariant = Color(0xFFBCCBC1),
    outline = Color(0xFF8A9A8F),
    outlineVariant = Color(0xFF435348),
)

private val type = Typography().run {
    copy(
        headlineLarge = headlineLarge.copy(fontFamily = FontFamily.Serif, fontWeight = FontWeight.Medium),
        headlineMedium = headlineMedium.copy(fontFamily = FontFamily.Serif, fontWeight = FontWeight.Medium),
        titleMedium = titleMedium.copy(fontWeight = FontWeight.SemiBold),
    )
}

@Composable
internal fun SealTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = if (isSystemInDarkTheme()) darkColors else lightColors,
        typography = type,
        content = content,
    )
}
