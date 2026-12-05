package dev.local.hifi.ui.shell

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Box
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
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.core.LibraryGoto
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.sheetColor
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type

/**
 * The playing track's cover: a tap goes back to where the queue was started
 * ([LibraryGoto.Kind.Here]), a long press offers its album, its artist and its folder. [content]
 * is the cover, drawn with [Modifier] given to it (its size, shape and shadow come first).
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun CoverGoto(enabled: Boolean, onGoto: (LibraryGoto.Kind) -> Unit, content: @Composable (Modifier) -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    var open by remember { mutableStateOf(false) }
    Box {
        content(
            Modifier.combinedClickable(
                enabled = enabled,
                role = Role.Button,
                onClickLabel = s.t("np.openSource"),
                onLongClickLabel = s.t("np.gotoMenu"),
                onLongClick = { open = true },
                onClick = { onGoto(LibraryGoto.Kind.Here) },
            ),
        )
        DropdownMenu(open, onDismissRequest = { open = false }, containerColor = sheetColor(), shape = RoundedCornerShape(16.dp)) {
            listOf(
                Triple(LibraryGoto.Kind.Album, "mini.openAlbum", R.drawable.ic_album),
                Triple(LibraryGoto.Kind.Artist, "mini.openArtist", R.drawable.ic_headphones),
                Triple(LibraryGoto.Kind.Folder, "mini.openFolder", R.drawable.ic_folder),
            ).forEach { (kind, key, icon) ->
                DropdownMenuItem(
                    text = { Text(s.t(key), style = Type.bodyLarge, color = c.on) },
                    leadingIcon = { Ic(icon, c.mist, size = 20.dp) },
                    onClick = {
                        open = false
                        onGoto(kind)
                    },
                    colors = MenuDefaults.itemColors(textColor = c.on),
                )
            }
        }
    }
}
