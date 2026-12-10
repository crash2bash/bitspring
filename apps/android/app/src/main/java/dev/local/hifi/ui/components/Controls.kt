package dev.local.hifi.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.runtime.remember
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.ui.theme.GlassTint
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type
import dev.local.hifi.ui.theme.glass

// Small controls of the lists' toolbars and sheets, in both looks: the web's toolbar boxes (the
// "Hi-res only" switch, "Shuffle", the sort) as chips, a text field, a quiet underlined link.

/**
 * A chip of a toolbar: a switch when [on] is given (lit while on), else a button. Material: an
 * outline that fills tonally when on. Glass: a clear pane, a lit one when on (no blur of its
 * own: small panes over the backdrop don't show it, and each costs a pass).
 */
@Composable
fun ToolChip(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    on: Boolean = false,
    enabled: Boolean = true,
    label: String? = null,
    role: Role = Role.Button,
    content: @Composable RowScope.() -> Unit = {},
) {
    val t = LocalTokens.current
    val c = t.colors
    val shape = RoundedCornerShape(18.dp)
    val surface = when {
        t.look == Look.Glass -> Modifier.glass(shape, if (on) GlassTint.Lit else GlassTint.Clear, lift = false, blur = false)
        on -> Modifier.clip(shape).background(c.raised).border(1.dp, c.outline, shape)
        else -> Modifier.clip(shape).border(1.dp, c.outline, shape)
    }
    Row(
        modifier.height(36.dp).then(surface).clip(shape)
            .clickable(enabled = enabled, role = role, onClickLabel = label, onClick = onClick)
            .alpha(if (enabled) 1f else 0.45f)
            .padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        content = content,
    )
}

/** A chip's words: porcelain when on, mist when not. */
@Composable
fun ChipText(text: String, on: Boolean) {
    val c = LocalTokens.current.colors
    Text(text, style = Type.label, color = if (on) c.on else c.mist, maxLines = 1, overflow = TextOverflow.Ellipsis)
}

/** The "Hi-res only" chip's tick box: a box in every look (a round one would read as a radio button). */
@Composable
fun TickBox(on: Boolean) {
    val c = LocalTokens.current.colors
    val shape = RoundedCornerShape(4.dp)
    Box(
        Modifier.size(14.dp).clip(shape).then(if (on) Modifier.background(c.mark) else Modifier.border(1.5.dp, c.mist, shape)),
        contentAlignment = Alignment.Center,
    ) {
        if (on) Ic(R.drawable.ic_check, c.onMark, size = 12.dp)
    }
}

/**
 * A one-line text field: the search, a playlist's name. A pill of the toolbar's height;
 * [leading]: an icon before the words; a cross empties it. [password]: the words show as dots.
 */
@Composable
fun FieldBox(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
    leading: Int? = null,
    clearLabel: String? = null,
    imeAction: ImeAction = ImeAction.Done,
    onAction: () -> Unit = {},
    focus: FocusRequester? = null,
    height: Dp = 44.dp,
    keyboardType: KeyboardType = KeyboardType.Unspecified,
    onFocusLost: (() -> Unit)? = null,
    inputLabel: String? = null,
    password: Boolean = false,
) {
    val t = LocalTokens.current
    val c = t.colors
    val shape: Shape = RoundedCornerShape(height / 2)
    val surface = if (t.look == Look.Glass) Modifier.glass(shape, lift = false, blur = false) else Modifier.clip(shape).background(c.control)
    Row(
        modifier.fillMaxWidth().height(height).then(surface).padding(start = if (leading != null) 12.dp else 16.dp, end = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (leading != null) Ic(leading, c.mist, Modifier.padding(end = 8.dp), size = 20.dp)
        Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
            if (value.isEmpty()) Text(placeholder, style = Type.bodyLarge, color = c.mist, maxLines = 1, overflow = TextOverflow.Ellipsis)
            BasicTextField(
                value = value,
                onValueChange = onValueChange,
                singleLine = true,
                textStyle = Type.bodyLarge.copy(color = c.on),
                cursorBrush = SolidColor(c.on),
                keyboardOptions = KeyboardOptions(imeAction = imeAction, keyboardType = if (password) KeyboardType.Password else keyboardType),
                visualTransformation = if (password) PasswordVisualTransformation() else VisualTransformation.None,
                keyboardActions = KeyboardActions(onAny = { onAction() }),
                modifier = Modifier.fillMaxWidth().then(if (focus != null) Modifier.focusRequester(focus) else Modifier)
                    .then(if (onFocusLost != null) Modifier.leavesFocus(onFocusLost) else Modifier)
                    .then(if (inputLabel != null) Modifier.semantics { contentDescription = inputLabel } else Modifier),
            )
        }
        if (value.isNotEmpty() && clearLabel != null) {
            Box(Modifier.size(40.dp).clip(CircleShape).clickable(role = Role.Button) { onValueChange("") }, contentAlignment = Alignment.Center) {
                Ic(R.drawable.ic_close, c.mist, size = 18.dp, label = clearLabel)
            }
        }
    }
}

/** A quiet action in a line of text (swipe-free places: "Allow access", "Skip", "Cancel"): mist, underlined. */
@Composable
fun QuietLink(text: String, onClick: () -> Unit, modifier: Modifier = Modifier, enabled: Boolean = true) {
    val c = LocalTokens.current.colors
    Text(
        text,
        style = Type.body.copy(textDecoration = TextDecoration.Underline),
        color = c.mist,
        modifier = modifier.heightIn(min = 40.dp).clip(RoundedCornerShape(8.dp))
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .alpha(if (enabled) 1f else 0.45f)
            .padding(horizontal = 4.dp, vertical = 10.dp),
    )
}

/** Calls [onLeave] when the field, having had the focus, loses it (the web's `onblur`). */
@Composable
private fun Modifier.leavesFocus(onLeave: () -> Unit): Modifier {
    val had = remember { booleanArrayOf(false) }
    return onFocusChanged {
        if (it.isFocused) had[0] = true
        else if (had[0]) {
            had[0] = false
            onLeave()
        }
    }
}

/**
 * Text of several lines (a pasted track list): the field's surface as a rounded box at least
 * [minHeight] tall, growing with what is in it.
 */
@Composable
fun TextArea(value: String, onValueChange: (String) -> Unit, placeholder: String, modifier: Modifier = Modifier, minHeight: Dp = 160.dp) {
    val t = LocalTokens.current
    val c = t.colors
    val shape = RoundedCornerShape(18.dp)
    val surface = if (t.look == Look.Glass) Modifier.glass(shape, lift = false, blur = false) else Modifier.clip(shape).background(c.control)
    Box(modifier.fillMaxWidth().heightIn(min = minHeight).then(surface).padding(horizontal = 16.dp, vertical = 12.dp)) {
        if (value.isEmpty()) Text(placeholder, style = Type.bodyLarge, color = c.mistDim)
        BasicTextField(
            value = value,
            onValueChange = onValueChange,
            textStyle = Type.bodyLarge.copy(color = c.on),
            cursorBrush = SolidColor(c.on),
            modifier = Modifier.fillMaxWidth().heightIn(min = minHeight - 24.dp),
        )
    }
}
