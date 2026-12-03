package dev.local.hifi.core

import kotlinx.serialization.Serializable

// Qobuz and TIDAL as the commands answer them (api.ts STrack, SAlbum, SPlaylist), the shapes
// the library's lists take them in (streamToLib, streamAlbumToLib), and the sign-in page's
// redirect, caught as stream_on.rs catches it in a window of its own.

@Serializable
data class STrack(
    val uri: String,
    val service: String? = null,
    val id: String = "",
    val title: String,
    val artist: String? = null,
    val album: String? = null,
    val albumId: String? = null,
    val albumArtist: String? = null,
    val year: String? = null,
    val duration: Double = 0.0,
    val trackNumber: Int? = null,
    val discNumber: Int? = null,
    val cover: String? = null,
    val isrc: String? = null,
    val bits: Int? = null,
    val rate: Int? = null,
    val hiRes: Boolean = false,
    val streamable: Boolean = true,
)

@Serializable
data class SAlbum(
    val id: String,
    val service: String? = null,
    val title: String,
    val artist: String = "",
    val year: String? = null,
    val genre: String? = null,
    val cover: String? = null,
    val trackCount: Int = 0,
    val duration: Double = 0.0,
    val bits: Int? = null,
    val rate: Int? = null,
    val hiRes: Boolean = false,
)

@Serializable
data class SPlaylist(
    val id: String,
    val service: String? = null,
    val name: String = "",
    val trackCount: Int = 0,
    val cover: String? = null,
    val owner: String? = null,
)

@Serializable
data class SearchResult(val albums: List<SAlbum> = emptyList(), val tracks: List<STrack> = emptyList())

@Serializable
data class SAlbumPage(val album: SAlbum, val tracks: List<STrack> = emptyList())

@Serializable
data class SPlaylistPage(val playlist: SPlaylist, val tracks: List<STrack> = emptyList())

/** The services, in the switch's order. */
val SERVICES = listOf("qobuz", "tidal")

/** The stream qualities, best first (the web's select). */
val STREAM_QUALITIES = listOf("max", "hires96", "cd")

/** A streaming track as the track lists show it (api.ts streamToLib). */
fun STrack.toLib() = LibTrack(
    path = uri, title = title, artist = artist, albumArtist = albumArtist, album = album, year = year,
    trackNumber = trackNumber, discNumber = discNumber, duration = duration, sampleRate = rate ?: 0, bits = bits,
    channels = 2, format = if (rate != null) "FLAC" else if (hiRes) "FLAC hi-res" else "FLAC", lossless = true,
    hasCover = cover != null, albumId = albumId.orEmpty(), hiRes = hiRes,
)

/** api.ts entryFromStream: the recording code goes along (what finds it again elsewhere). */
fun STrack.entry() = PlaylistEntry(uri = uri, title = title, artist = artist, album = album, duration = duration.takeIf { it > 0 }, isrc = isrc)

/** What the queue shows for a streamed track until it plays (labels.svelte.ts `remember`). */
fun STrack.label() = LibTrack(path = uri, title = title, artist = artist, albumArtist = albumArtist, album = album, duration = duration, sampleRate = rate ?: 0, channels = 2, format = "FLAC")

/**
 * The sign-in page went to [url]: whether that is the address the sign-in waits for (it starts
 * with the `redirect` of the `streaming-login` event). Only http(s) addresses count, and an
 * empty prefix never matches: a page must not end a sign-in by itself.
 */
fun isSignInRedirect(url: String?, redirect: String): Boolean =
    url != null && redirect.isNotEmpty() && url.startsWith(redirect) && (redirect.startsWith("http://") || redirect.startsWith("https://"))

/**
 * The origin (`scheme://host[:port]`) of an http(s) address a sign-in page visited, whose web
 * storage goes when the page closes; null for anything else (a `data:` page, `about:blank`) and
 * for [keep]: the old web UI's origin, whose localStorage holds the settings of the versions
 * before this one in the same WebView profile (WebStorageReader), left alone for a downgrade
 * and for an import tried again.
 */
fun signInOrigin(url: String?, keep: String): String? {
    val u = runCatching { java.net.URI(url ?: return null) }.getOrNull() ?: return null
    val scheme = u.scheme?.lowercase()?.takeIf { it == "http" || it == "https" } ?: return null
    val host = u.host?.lowercase()?.takeIf { it.isNotEmpty() } ?: return null
    val origin = if (u.port >= 0) "$scheme://$host:${u.port}" else "$scheme://$host"
    return origin.takeIf { it != keep.lowercase().trimEnd('/') }
}
