package dev.local.hifi.core

import kotlinx.serialization.Serializable

/**
 * A command from the phone remote or the local API (the `remote` event, api.ts's
 * `RemoteCommand`), carried out by the player like its own keys. `kind`: toggle, next, prev,
 * pause, resume, stop; shuffle (`on`, or flip), repeat (`mode`, or the next one), seek (`secs`),
 * jump (`index`), play and enqueue (`paths`, `index`).
 */
@Serializable
data class RemoteCommand(
    val kind: String,
    val on: Boolean? = null,
    val mode: String? = null,
    val secs: Double? = null,
    val index: Int? = null,
    val paths: List<String>? = null,
)
