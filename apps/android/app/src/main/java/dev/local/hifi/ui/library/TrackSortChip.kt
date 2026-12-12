package dev.local.hifi.ui.library

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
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
import dev.local.hifi.core.FolderSort
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.ChipText
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.ToolChip
import dev.local.hifi.ui.components.sheetColor
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type

/**
 * The order of a folder's tracks, as a chip that opens the choices (the album order's chip, for
 * tracks): in the Folders section and in a folder on a media server. [ownOrder] names
 * [FolderSort.Name] there: "by file name", "as on the server".
 */
@Composable
fun TrackSortChip(selected: FolderSort, choices: List<FolderSort>, ownOrder: String, onSelect: (FolderSort) -> Unit, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    var open by remember { mutableStateOf(false) }
    fun label(k: FolderSort) = s.t(
        when (k) {
            FolderSort.Name -> ownOrder
            // ("recently added", as the albums' order says it)
            FolderSort.Added -> "lib.sort.added"
            else -> "lib.trackSort.${k.id}"
        },
    )
    Box(modifier) {
        ToolChip(onClick = { open = true }, label = s.t("lib.trackSortLabel")) {
            ChipText(label(selected), false)
            Ic(R.drawable.ic_arrow_drop_down, c.mist, Modifier.padding(start = 0.dp), size = 20.dp)
        }
        DropdownMenu(open, onDismissRequest = { open = false }, containerColor = sheetColor(), shape = RoundedCornerShape(16.dp)) {
            choices.forEach { k ->
                DropdownMenuItem(
                    text = { Text(label(k), style = Type.bodyLarge, color = c.on) },
                    onClick = {
                        onSelect(k)
                        open = false
                    },
                    trailingIcon = if (k == selected) ({ Ic(R.drawable.ic_check, c.on, size = 18.dp) }) else null,
                    colors = MenuDefaults.itemColors(textColor = c.on),
                )
            }
        }
    }
}
