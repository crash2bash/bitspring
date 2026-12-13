package dev.local.hifi.core

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.encodeToJsonElement

// Folders on the network pinned to the top of the Network tab, to open in one tap without walking
// down from the server's top (docs/network-sources.md). Kept as "net.pins" in ui-settings.json,
// so a settings backup carries them; a pinned folder of a server forgotten goes with it.

/** A folder opened on the way to a pinned one: what `network_browse` takes, and its name. */
@Serializable
data class PinStep(val folder: String, val title: String)

/**
 * A folder pinned: the server it is on (its id, kind and name, for when it isn't listed now) and
 * the folders from the server's top down to it, so Up walks back the way it was reached.
 */
@Serializable
data class NetPin(val server: String, val kind: String, val serverName: String, val path: List<PinStep>) {
    val folder: String get() = path.last().folder
    val title: String get() = path.last().title

    fun isOf(server: String, folder: String?) = this.server == server && this.folder == folder
}

/** The pins as stored; one that can't be read (or leads nowhere) is left out, and a folder pinned
 *  twice (a hand-edited or merged file) is listed once, where it first was. */
fun netPins(stored: kotlinx.serialization.json.JsonElement?): List<NetPin> =
    (stored as? JsonArray)
        ?.mapNotNull { runCatching { Json.decodeFromJsonElement<NetPin>(it) }.getOrNull()?.takeIf { p -> p.path.isNotEmpty() } }
        ?.distinctBy { it.server to it.folder }
        .orEmpty()

/** [pins] with [pin] added at the end (once: pinned again, a folder keeps its place). */
fun withPin(pins: List<NetPin>, pin: NetPin): List<NetPin> = if (pins.any { it.isOf(pin.server, pin.folder) }) pins else pins + pin

/** [pins] without the folder [folder] of [server]. */
fun withoutPin(pins: List<NetPin>, server: String, folder: String): List<NetPin> = pins.filterNot { it.isOf(server, folder) }

/** The folders pinned, in the order they were pinned. */
var UiSettings.netPins: List<NetPin>
    get() = netPins(this["net.pins"])
    set(pins) = set("net.pins", Json.encodeToJsonElement(pins))
