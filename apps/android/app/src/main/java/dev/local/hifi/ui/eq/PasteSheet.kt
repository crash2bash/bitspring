package dev.local.hifi.ui.eq

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.FieldBox
import dev.local.hifi.ui.components.FullSheet
import dev.local.hifi.ui.components.QuietLink
import dev.local.hifi.ui.components.TextArea
import dev.local.hifi.ui.library.PillButton
import dev.local.hifi.ui.library.alphaIf

/** "Paste a preset" (the web's paste dialog, as a phone sheet): a name, the text, Import. The
 *  new preset plays on the picked output. */
@Composable
fun PasteSheet(state: EqualizerState) {
    val s = LocalStrings.current
    FullSheet(state.pasting, s.t("eq.pasteTitle"), onClose = { state.pasting = false }) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 16.dp, end = 16.dp, bottom = 24.dp)) {
            Fine(s.t("eq.pasteHint"), Modifier.padding(bottom = 12.dp))
            FieldBox(
                state.pasteName,
                { state.pasteName = it },
                placeholder = s.t("eq.defaultName"),
                modifier = Modifier.semantics { contentDescription = s.t("eq.name") },
            )
            TextArea(
                state.pasteText,
                { state.pasteText = it },
                placeholder = "Preamp: -6.4 dB\nFilter 1: ON LSC Fc 105 Hz Gain 6.0 dB Q 0.70\nFilter 2: ON PK Fc 2700 Hz Gain -3.1 dB Q 1.41",
                modifier = Modifier.padding(top = 10.dp),
                minHeight = 220.dp,
            )
            Row(Modifier.padding(top = 14.dp), horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
                val ready = state.pasteText.isNotBlank()
                PillButton(s.t("eq.pasteImport"), primary = true, Modifier.alphaIf(!ready)) { if (ready) state.importText(s) }
                QuietLink(s.t("eq.cancel"), { state.pasting = false })
            }
            ErrorLine(state)
        }
    }
}
