package dev.local.hifi.ui.player

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.local.hifi.core.deviceLabel
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.library.PillButton
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type

/**
 * "Bit-perfect for USB DACs" is on, but Android's access to the DAC was refused or never
 * answered (perhaps a wrong tap): the sound goes through Android's mixer. Said where the reason
 * is looked for (the Signal face, the output sheet), with the way to have Android ask again.
 */
@Composable
fun UsbNoAccessNotice(deviceName: String, onAskAgain: () -> Unit, modifier: Modifier = Modifier) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    Column(modifier) {
        Text(s.t("usb.noAccess", "device" to s.deviceLabel(deviceName)), style = Type.body, color = c.on)
        Text(s.t("usb.askAgainHelp"), style = Type.small, color = c.mist, modifier = Modifier.padding(top = 4.dp, bottom = 10.dp))
        PillButton(s.t("usb.askAgain"), primary = false, onClick = onAskAgain)
    }
}
