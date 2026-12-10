package dev.local.hifi.ui.network

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import dev.local.hifi.core.errorText
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.FieldBox
import dev.local.hifi.ui.components.QuietLink
import dev.local.hifi.ui.library.PillButton
import dev.local.hifi.ui.shell.AppSheet
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type

/**
 * A computer with shared folders (SMB): "Add a computer", or the sign-in a share asked for (the
 * address filled in, the focus on the user name). The address, the user name and password (both
 * left empty: a guest), the share (for a server that doesn't list its shares) and the name the
 * list shows. "Connect" checks the account with the server; it is kept only if the server takes
 * it, and the password stays on this phone, sealed by its Keystore (core/Secrets.kt).
 */
@Composable
fun SmbSheet(state: NetworkState) {
    val f = state.form ?: return
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    AppSheet(onDismiss = state::closeForm) {
        val asked = f.server
        val focus = remember { FocusRequester() }
        val focusManager = LocalFocusManager.current
        // (The field's own action replaces the keyboard's "Next": the focus is moved here.)
        val next = { focusManager.moveFocus(FocusDirection.Down); Unit }
        // A share asked: its address is known, the user name comes next.
        LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
        Text(
            if (asked != null) s.t("net.signInTo", "server" to asked.name) else s.t("net.add"),
            style = Type.heading,
            color = c.on,
            modifier = Modifier.padding(bottom = 6.dp),
        )
        Text(s.t(if (asked != null) "net.signInHelp" else "net.addHelp"), style = Type.small, color = c.mist, modifier = Modifier.padding(bottom = 12.dp))
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Field(s.t("net.address")) {
                FieldBox(
                    f.host, { v -> state.editForm { copy(host = v) } }, s.t("net.addressHint"),
                    keyboardType = KeyboardType.Uri, imeAction = ImeAction.Next, onAction = next, inputLabel = s.t("net.address"),
                    focus = if (asked == null) focus else null,
                )
            }
            Field(s.t("net.user")) {
                FieldBox(
                    f.user, { v -> state.editForm { copy(user = v) } }, s.t("net.optional"),
                    keyboardType = KeyboardType.Ascii, imeAction = ImeAction.Next, onAction = next, inputLabel = s.t("net.user"),
                    focus = if (asked != null) focus else null,
                )
            }
            Field(s.t("net.password")) {
                FieldBox(
                    f.password, { v -> state.editForm { copy(password = v) } }, s.t("net.optional"),
                    password = true, imeAction = if (asked != null) ImeAction.Go else ImeAction.Next, inputLabel = s.t("net.password"),
                    onAction = { if (asked != null) state.submitForm() else next() },
                )
            }
            Field(s.t("net.share")) {
                FieldBox(
                    f.share, { v -> state.editForm { copy(share = v) } }, s.t("net.shareHint"),
                    keyboardType = KeyboardType.Uri, imeAction = ImeAction.Next, onAction = next, inputLabel = s.t("net.share"),
                )
            }
            Field(s.t("net.name")) {
                FieldBox(
                    f.name, { v -> state.editForm { copy(name = v) } }, s.t("net.nameHint"),
                    imeAction = ImeAction.Go, inputLabel = s.t("net.name"), onAction = state::submitForm,
                )
            }
        }
        Text(s.t("net.guest"), style = Type.small, color = c.mist, modifier = Modifier.padding(top = 10.dp))
        f.error?.let { e ->
            Text(
                if (e.code == "networkLogin") s.t("net.refused", "server" to (e.server ?: f.host)) else s.errorText(e),
                style = Type.body,
                color = c.alarm,
                modifier = Modifier.padding(top = 10.dp).semantics { liveRegion = LiveRegionMode.Assertive },
            )
        }
        Row(Modifier.padding(top = 18.dp), horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
            PillButton(
                s.t(if (f.busy) "net.connecting" else "net.connect"),
                primary = true,
                enabled = !f.busy && f.host.isNotBlank(),
                onClick = state::submitForm,
            )
            QuietLink(s.t("pl.cancel"), state::closeForm)
        }
    }
}

/** A field with its name above it. */
@Composable
private fun Field(label: String, content: @Composable () -> Unit) {
    val c = LocalTokens.current.colors
    Column(Modifier.padding(top = 6.dp)) {
        Text(label, style = Type.label, color = c.mist, modifier = Modifier.padding(start = 4.dp, bottom = 4.dp))
        content()
    }
}
