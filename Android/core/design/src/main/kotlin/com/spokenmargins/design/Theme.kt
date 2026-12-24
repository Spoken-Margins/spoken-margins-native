package com.spokenmargins.design

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp

/** The colour tokens of Design/visual-language.md. Colour never carries meaning alone: pair it with a shape, icon or label. */
@Immutable
data class MarginColors(
    val bone: Color, val background: Color, val panel: Color, val text: Color, val secondaryText: Color, val border: Color,
    val evergreen: Color, val primaryAction: Color, val softGreen: Color, val captureBackground: Color, val captureText: Color,
    val ochre: Color, val ochreText: Color, val plum: Color, val coral: Color, val listeningBackground: Color,
    val listeningAccent: Color, val dangerText: Color, val dangerBackground: Color,
)

private val Light = MarginColors(
    bone = Color(0xFFF7F2E3), background = Color(0xFFF5F7F0), panel = Color(0xFFFFFFFF), text = Color(0xFF17211C),
    secondaryText = Color(0xFF5E6E66), border = Color(0xFFD6DECF), evergreen = Color(0xFF144C36), primaryAction = Color(0xFF145238),
    softGreen = Color(0xFFE8F0E0), captureBackground = Color(0xFFFFF0BE), captureText = Color(0xFF141A14), ochre = Color(0xFFC28529),
    ochreText = Color(0xFF8C5400), plum = Color(0xFF633D7A), coral = Color(0xFFB24533), listeningBackground = Color(0xFF17392F),
    listeningAccent = Color(0xFFDBED8D), dangerText = Color(0xFF8C211C), dangerBackground = Color(0xFFF5E0DB),
)

private val Dark = MarginColors(
    bone = Color(0xFF141A17), background = Color(0xFF121714), panel = Color(0xFF212924), text = Color(0xFFEBF2E8),
    secondaryText = Color(0xFFA8B8AD), border = Color(0xFF47574C), evergreen = Color(0xFF7AD69E), primaryAction = Color(0xFF1F5C3B),
    softGreen = Color(0xFF2E4033), captureBackground = Color(0xFFFFF0BE), captureText = Color(0xFF141A14), ochre = Color(0xFFF0B852),
    ochreText = Color(0xFFF0B852), plum = Color(0xFFC79EE0), coral = Color(0xFFFF917A), listeningBackground = Color(0xFF17392F),
    listeningAccent = Color(0xFFDBED8D), dangerText = Color(0xFFFF8C7A), dangerBackground = Color(0xFF572621),
)

private val LocalMarginColors = staticCompositionLocalOf { Light }

object MarginTheme {
    val colors: MarginColors @Composable get() = LocalMarginColors.current
}

/** One serif title per screen, never a serif paragraph. */
private val Type = Typography().run {
    fun androidx.compose.ui.text.TextStyle.serif() = copy(fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold)
    copy(
        displaySmall = displaySmall.serif(), headlineLarge = headlineLarge.serif(), headlineMedium = headlineMedium.serif(),
        headlineSmall = headlineSmall.serif(), titleLarge = titleLarge.serif(), titleMedium = titleMedium.copy(fontWeight = FontWeight.SemiBold),
    )
}

private val Corners = Shapes(
    extraSmall = RoundedCornerShape(8.dp), small = RoundedCornerShape(12.dp), medium = RoundedCornerShape(14.dp),
    large = RoundedCornerShape(18.dp), extraLarge = RoundedCornerShape(28.dp),
)

@Composable
fun SpokenMarginsTheme(dark: Boolean = isSystemInDarkTheme(), content: @Composable () -> Unit) {
    val c = if (dark) Dark else Light
    val scheme = (if (dark) darkColorScheme() else lightColorScheme()).copy(
        primary = c.evergreen, onPrimary = if (dark) c.bone else Color.White, primaryContainer = c.softGreen, onPrimaryContainer = c.text,
        secondary = c.ochre, onSecondary = c.captureText, secondaryContainer = c.softGreen, onSecondaryContainer = c.text,
        tertiary = c.plum, background = c.bone, onBackground = c.text, surface = c.bone, onSurface = c.text,
        surfaceVariant = c.panel, onSurfaceVariant = c.secondaryText, surfaceTint = Color.Transparent,
        surfaceContainerLowest = c.panel, surfaceContainerLow = c.panel, surfaceContainer = c.panel, surfaceContainerHigh = c.panel,
        surfaceContainerHighest = c.panel, outline = c.border, outlineVariant = c.border, error = c.dangerText, errorContainer = c.dangerBackground,
    )
    CompositionLocalProvider(LocalMarginColors provides c) {
        MaterialTheme(colorScheme = scheme, typography = Type, shapes = Corners, content = content)
    }
}
