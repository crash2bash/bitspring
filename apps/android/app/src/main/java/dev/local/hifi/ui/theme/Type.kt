package dev.local.hifi.ui.theme

import androidx.compose.material3.Typography
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import dev.local.hifi.R

/** Barlow for text. Bundled with Latin, Latin Extended and Vietnamese; other scripts fall back to the system font. */
val Barlow = FontFamily(
    Font(R.font.barlow_regular, FontWeight.Normal),
    Font(R.font.barlow_medium, FontWeight.Medium),
    Font(R.font.barlow_semibold, FontWeight.SemiBold),
)

/** Barlow Semi Condensed for numbers and headings: the readout's digits, the title. */
val BarlowSemiCondensed = FontFamily(
    Font(R.font.barlow_semi_condensed_medium, FontWeight.Medium),
    Font(R.font.barlow_semi_condensed_semibold, FontWeight.SemiBold),
)

private val trim = LineHeightStyle(LineHeightStyle.Alignment.Center, LineHeightStyle.Trim.None)

/** The app's type: one scale for both looks. */
object Type {
    /** "192", "32": the readout's big numbers. */
    val digits = TextStyle(fontFamily = BarlowSemiCondensed, fontWeight = FontWeight.SemiBold, fontSize = 52.sp, lineHeight = 52.sp, letterSpacing = (-0.01).em, fontFeatureSettings = "tnum")
    /** "kHz", "bit" beside the digits. */
    val unit = TextStyle(fontFamily = BarlowSemiCondensed, fontWeight = FontWeight.Medium, fontSize = 20.sp, lineHeight = 20.sp)
    /** The track's title on the player. */
    val title = TextStyle(fontFamily = BarlowSemiCondensed, fontWeight = FontWeight.SemiBold, fontSize = 26.sp, lineHeight = 30.sp)
    /** A screen's heading (Settings, Library). */
    val heading = TextStyle(fontFamily = BarlowSemiCondensed, fontWeight = FontWeight.SemiBold, fontSize = 28.sp, lineHeight = 32.sp)
    /** A group's heading inside a screen. */
    val section = TextStyle(fontFamily = BarlowSemiCondensed, fontWeight = FontWeight.SemiBold, fontSize = 18.sp, lineHeight = 22.sp)
    val body = TextStyle(fontFamily = Barlow, fontWeight = FontWeight.Normal, fontSize = 14.sp, lineHeight = 19.sp, lineHeightStyle = trim)
    val bodyLarge = TextStyle(fontFamily = Barlow, fontWeight = FontWeight.Normal, fontSize = 16.sp, lineHeight = 22.sp)
    val label = TextStyle(fontFamily = Barlow, fontWeight = FontWeight.Medium, fontSize = 14.sp, lineHeight = 18.sp)
    val small = TextStyle(fontFamily = Barlow, fontWeight = FontWeight.Normal, fontSize = 13.sp, lineHeight = 16.sp)
    val caption = TextStyle(fontFamily = Barlow, fontWeight = FontWeight.Normal, fontSize = 12.sp, lineHeight = 15.sp)
    val tab = TextStyle(fontFamily = Barlow, fontWeight = FontWeight.Medium, fontSize = 12.sp, lineHeight = 16.sp)
    /** Times and dB figures: Barlow's own digits, all one width so they don't shuffle. */
    val figures = TextStyle(fontFamily = Barlow, fontWeight = FontWeight.Normal, fontSize = 12.sp, lineHeight = 15.sp, fontFeatureSettings = "tnum")

    /** Material's roles, filled from the same scale so its components match ours. */
    val material = Typography(
        displayLarge = digits,
        headlineMedium = heading,
        titleLarge = title,
        titleMedium = section,
        titleSmall = label,
        bodyLarge = bodyLarge,
        bodyMedium = body,
        bodySmall = small,
        labelLarge = label,
        labelMedium = tab,
        labelSmall = caption,
    )
}
