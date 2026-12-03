package dev.local.hifi.ui.eq

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MenuDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.ui.components.ChipText
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.ToolChip
import dev.local.hifi.ui.components.sheetColor
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type

// The editor's menus (the web's .menu-wrap): a chip that opens a list of actions, opaque in both
// looks like the app's other menus.

/** A chip ([text] with a drop arrow, or an [icon] alone) opening a menu; [content] gets `close`. */
@Composable
fun MenuChip(
    text: String?,
    modifier: Modifier = Modifier,
    icon: Int? = null,
    label: String? = text,
    enabled: Boolean = true,
    content: @Composable ColumnScope.(close: () -> Unit) -> Unit,
) {
    val c = LocalTokens.current.colors
    var open by remember { mutableStateOf(false) }
    Box(modifier) {
        ToolChip(onClick = { open = true }, enabled = enabled, label = label) {
            if (icon != null) Ic(icon, c.on, size = 20.dp, label = label)
            if (text != null) {
                ChipText(text, on = false)
                Ic(R.drawable.ic_arrow_drop_down, c.mist, size = 20.dp)
            }
        }
        DropdownMenu(open, onDismissRequest = { open = false }, containerColor = sheetColor(), shape = RoundedCornerShape(16.dp)) {
            content { open = false }
        }
    }
}

@Composable
fun MenuItem(text: String, selected: Boolean = false, onClick: () -> Unit) {
    val c = LocalTokens.current.colors
    DropdownMenuItem(
        text = { Text(text, style = if (selected) Type.label else Type.bodyLarge, color = c.on, modifier = Modifier.widthIn(max = 300.dp)) },
        onClick = onClick,
        trailingIcon = if (selected) ({ Ic(R.drawable.ic_check, c.on, size = 20.dp) }) else null,
        colors = MenuDefaults.itemColors(textColor = c.on),
    )
}

/** The words above a menu's choices ("Start from"). */
@Composable
fun MenuTitle(text: String) {
    Text(text, style = Type.small, color = LocalTokens.current.colors.mist, modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp))
}

/** A line of help at a menu's end. */
@Composable
fun MenuNote(text: String) {
    Text(text, style = Type.small, color = LocalTokens.current.colors.mist, modifier = Modifier.widthIn(max = 280.dp).padding(horizontal = 16.dp, vertical = 8.dp))
}

@Composable
fun MenuDivider() {
    HorizontalDivider(Modifier.padding(vertical = 4.dp), color = LocalTokens.current.colors.outline)
}
