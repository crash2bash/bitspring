package dev.local.hifi.ui.components

import androidx.annotation.DrawableRes
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.isTraversalGroup
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.local.hifi.ui.theme.Barlow
import dev.local.hifi.ui.theme.Palette

/** A Material Symbols icon from res/drawable, decorative unless [label] says what it means. */
@Composable
fun Ic(@DrawableRes res: Int, tint: Color, modifier: Modifier = Modifier, size: Dp = 24.dp, label: String? = null) {
    Icon(painterResource(res), contentDescription = label, tint = tint, modifier = modifier.size(size))
}

/** The signal lamp's dot. */
@Composable
fun Dot(color: Color, modifier: Modifier = Modifier, size: Dp = 8.dp) {
    Box(modifier.size(size).clip(CircleShape).background(color))
}

/** A count on a tab (the queue's length). */
@Composable
fun CountBadge(count: Int, modifier: Modifier = Modifier, height: Dp = 16.dp) {
    Box(
        modifier
            .defaultMinSize(minWidth = height, minHeight = height)
            .clip(RoundedCornerShape(height / 2))
            .background(Color(0xFFDFE6E3))
            .padding(horizontal = 4.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            if (count > 99) "99+" else count.toString(),
            color = Palette.Ink,
            fontFamily = Barlow,
            fontWeight = FontWeight.SemiBold,
            fontSize = 11.sp,
            lineHeight = 11.sp,
            textAlign = TextAlign.Center,
        )
    }
}

/** A group's name for a screen reader (the web's `aria-label` on a radio group, a region): said
 *  as the reader enters it, the group's own controls read one by one after it. */
fun Modifier.groupLabel(label: String): Modifier = semantics {
    contentDescription = label
    isTraversalGroup = true
}
