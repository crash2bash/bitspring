package dev.local.hifi.ui.theme

import androidx.compose.ui.graphics.Color

/**
 * The brand's colours (apps/desktop/src/lib/theme.css): an anodised hardware panel, slate
 * housing and porcelain legends, brass for an untouched signal (gold-plated contacts), violet
 * for a processed one. Brass and violet mean the signal and nothing else.
 */
object Palette {
    val Brass = Color(0xFFC9A45C)
    val Violet = Color(0xFF8C7AE6)
    val Alarm = Color(0xFFE5625E)
    val Porcelain = Color(0xFFE8EDEA)
    /** Solid dark for text and strokes on light fills, in every look. */
    val Ink = Color(0xFF121D23)

    val Slate900 = Color(0xFF121D23)
    val Slate800 = Color(0xFF16232A)
    val Slate700 = Color(0xFF1F3039)
    val Slate600 = Color(0xFF2B414C)
    val Slate500 = Color(0xFF3D5763)
    val Mist = Color(0xFF8FA3A8)
    val MistDim = Color(0xFF62777D)
}
