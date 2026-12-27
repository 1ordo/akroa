// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.ui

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
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** Colours that carry meaning beyond Material's roles. The values are the ones the web pages use. */
@Immutable
data class AkroaColors(
    /** The accent: recording, and whatever wants an answer. */
    val record: Color,
    val privateTint: Color,
    val privateContainer: Color,
    val workTint: Color,
    val workContainer: Color,
    /** Text on a solid Private or Work fill, such as the thumb of the mode switch. */
    val onMode: Color,
    /** Sent, ready, allowed. */
    val good: Color,
    /** On its way: waiting, sending, being processed. */
    val wait: Color,
    val waitContainer: Color,
)

private val Accent = Color(0xFFFF5A3C)
private val AccentOnLight = Color(0xFFD2381C)

private val LightExtra = AkroaColors(
    record = AccentOnLight,
    privateTint = Color(0xFF6650C4),
    privateContainer = Color(0xFFE9E4FB),
    workTint = Color(0xFF0B7566),
    workContainer = Color(0xFFDCF1EC),
    onMode = Color(0xFFFFFFFF),
    good = Color(0xFF0B7566),
    wait = Color(0xFF9A6410),
    waitContainer = Color(0xFFF8EBCF),
)

private val DarkExtra = AkroaColors(
    record = Accent,
    privateTint = Color(0xFFA78BFA),
    privateContainer = Color(0xFF1D1638),
    workTint = Color(0xFF3DDBB4),
    workContainer = Color(0xFF0A2A23),
    onMode = Color(0xFF050505),
    good = Color(0xFF3DDBB4),
    wait = Color(0xFFF0B44C),
    waitContainer = Color(0xFF2B200A),
)

// Paper, card, ink, soft, line, hover and selected, as the web pages name them.
private val Light = lightColorScheme(
    primary = Color(0xFF0A0A0A),
    onPrimary = Color(0xFFFFFFFF),
    primaryContainer = Color(0xFFE9E9EC),
    onPrimaryContainer = Color(0xFF0A0A0A),
    secondary = Color(0xFF9A6410),
    onSecondary = Color(0xFFFFFFFF),
    background = Color(0xFFFAFAFA),
    onBackground = Color(0xFF0A0A0A),
    surface = Color(0xFFFAFAFA),
    onSurface = Color(0xFF0A0A0A),
    surfaceVariant = Color(0xFFF0F0F2),
    onSurfaceVariant = Color(0xFF63636B),
    surfaceContainerLowest = Color(0xFFFFFFFF),
    surfaceContainerLow = Color(0xFFFFFFFF),
    surfaceContainer = Color(0xFFFFFFFF),
    surfaceContainerHigh = Color(0xFFFFFFFF),
    surfaceContainerHighest = Color(0xFFE9E9EC),
    inverseSurface = Color(0xFF0A0A0A),
    inverseOnSurface = Color(0xFFFAFAFA),
    inversePrimary = Color(0xFFFF5A3C),
    outline = Color(0xFF8D8D95),
    outlineVariant = Color(0xFFE4E4E8),
    error = Color(0xFFC8412B),
    onError = Color(0xFFFFFFFF),
    errorContainer = Color(0xFFFBE5E0),
    onErrorContainer = Color(0xFF5F1A0C),
)

// True black, as on the web pages.
private val Dark = darkColorScheme(
    primary = Color(0xFFF5F5F6),
    onPrimary = Color(0xFF000000),
    primaryContainer = Color(0xFF1A1A1D),
    onPrimaryContainer = Color(0xFFF5F5F6),
    secondary = Color(0xFFF0B44C),
    onSecondary = Color(0xFF000000),
    background = Color(0xFF000000),
    onBackground = Color(0xFFF5F5F6),
    surface = Color(0xFF000000),
    onSurface = Color(0xFFF5F5F6),
    surfaceVariant = Color(0xFF151517),
    onSurfaceVariant = Color(0xFF8D8D95),
    surfaceContainerLowest = Color(0xFF000000),
    surfaceContainerLow = Color(0xFF0A0A0B),
    surfaceContainer = Color(0xFF0A0A0B),
    surfaceContainerHigh = Color(0xFF151517),
    surfaceContainerHighest = Color(0xFF1A1A1D),
    inverseSurface = Color(0xFFF5F5F6),
    inverseOnSurface = Color(0xFF000000),
    inversePrimary = Color(0xFFD2381C),
    outline = Color(0xFF55555C),
    outlineVariant = Color(0xFF1E1E21),
    error = Color(0xFFFF6B5E),
    onError = Color(0xFF1A0503),
    errorContainer = Color(0xFF2E1210),
    onErrorContainer = Color(0xFFFFD9CF),
)

// Fields and small things 10 dp, cards 12 dp, dialogs and sheets 16 dp.
private val Corners = Shapes(
    extraSmall = RoundedCornerShape(10.dp),
    small = RoundedCornerShape(10.dp),
    medium = RoundedCornerShape(12.dp),
    large = RoundedCornerShape(12.dp),
    extraLarge = RoundedCornerShape(16.dp),
)

val LocalAkroaColors = staticCompositionLocalOf { LightExtra }

private val Type = Typography().let { base ->
    base.copy(
        // The timer: large, even-width digits so it does not jitter as it counts.
        displayLarge = TextStyle(fontSize = 60.sp, lineHeight = 68.sp, fontWeight = FontWeight.Light, fontFeatureSettings = "tnum"),
        headlineMedium = base.headlineMedium.copy(fontWeight = FontWeight.SemiBold, letterSpacing = (-0.4).sp),
        titleLarge = base.titleLarge.copy(fontWeight = FontWeight.SemiBold, letterSpacing = (-0.2).sp),
        titleMedium = base.titleMedium.copy(fontWeight = FontWeight.SemiBold, letterSpacing = 0.sp),
        labelLarge = base.labelLarge.copy(fontWeight = FontWeight.SemiBold),
    )
}

@Composable
fun AkroaTheme(content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    CompositionLocalProvider(LocalAkroaColors provides if (dark) DarkExtra else LightExtra) {
        MaterialTheme(colorScheme = if (dark) Dark else Light, typography = Type, shapes = Corners, content = content)
    }
}
