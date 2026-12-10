package dev.local.hifi.ui.library

import android.util.Base64
import androidx.compose.runtime.staticCompositionLocalOf
import coil3.ImageLoader
import coil3.PlatformContext
import coil3.decode.DataSource
import coil3.decode.ImageSource
import coil3.fetch.FetchResult
import coil3.fetch.Fetcher
import coil3.fetch.SourceFetchResult
import coil3.key.Keyer
import coil3.request.Options
import dev.local.hifi.core.NowPlaying
import dev.local.hifi.core.PlayerApi
import okio.Buffer
import okio.FileSystem
import okio.Path.Companion.toPath
import java.io.FileNotFoundException

/**
 * An album's artwork as the engine keeps it (`cover_path`: the web UI's cover:// address):
 * cached embedded art, or the cover image next to the tracks. [small]: the grid's copy, at most
 * 512 px a side (made the first time it is asked for), so a scrolled grid decodes little.
 */
data class AlbumCover(val id: String, val small: Boolean)

/** A track's own artwork as `now_playing` carries it, a data URL, decoded off the main thread.
 *  Told apart by the track's [path] (comparing megabytes of text would cost more). */
class EmbeddedCover(val path: String, val dataUrl: String) {
    override fun equals(other: Any?) = other is EmbeddedCover && other.path == path && other.dataUrl === dataUrl
    override fun hashCode() = path.hashCode()
}

/**
 * A picture a network entry named (`NetEntry.art`: a media server's album art, a share's
 * folder cover), fetched by the core (`network_art`) the first time a row with it is drawn.
 */
data class NetworkArt(val url: String)

/**
 * What the player shows for [now]: the album's artwork when the library knows the track's album
 * (a file the engine has already, decoded straight from disk), else the track's own (a data
 * URL); the stand-in engine's is a file URL. Null: none, an initial stands in.
 */
fun nowCoverModel(now: NowPlaying?, albumOfPath: Map<String, String>): Any? {
    now ?: return null
    albumOfPath[now.path]?.takeIf { it.isNotEmpty() }?.let { return AlbumCover(it, small = false) }
    val cover = now.cover ?: return null
    return if (cover.startsWith("data:")) EmbeddedCover(now.path, cover) else cover
}

/** The artwork of what plays, for every place that shows it (player, mini player, backdrop). */
val LocalNowCover = staticCompositionLocalOf<Any?> { null }

/** Coil, with the two kinds of artwork above. Fetchers run on Coil's IO threads. */
fun coverImageLoader(context: PlatformContext, api: PlayerApi): ImageLoader =
    ImageLoader.Builder(context)
        .components {
            add(AlbumCoverFetcher.Factory(api))
            add(Keyer<AlbumCover> { data, _ -> "album-cover:${data.id}:${data.small}" })
            add(EmbeddedCoverFetcher.Factory())
            add(Keyer<EmbeddedCover> { data, _ -> "embedded-cover:${data.path}" })
            add(NetworkArtFetcher.Factory(api))
            add(Keyer<NetworkArt> { data, _ -> "network-art:${data.url}" })
        }
        .build()

private class AlbumCoverFetcher(private val data: AlbumCover, private val api: PlayerApi) : Fetcher {
    override suspend fun fetch(): FetchResult {
        // (An album without artwork: an error, and the tile shows its initial.)
        val path = api.coverPath(data.id, data.small) ?: throw FileNotFoundException("no cover for album ${data.id}")
        return SourceFetchResult(ImageSource(path.toPath(), FileSystem.SYSTEM), null, DataSource.DISK)
    }

    class Factory(private val api: PlayerApi) : Fetcher.Factory<AlbumCover> {
        override fun create(data: AlbumCover, options: Options, imageLoader: ImageLoader): Fetcher = AlbumCoverFetcher(data, api)
    }
}

private class EmbeddedCoverFetcher(private val data: EmbeddedCover) : Fetcher {
    override suspend fun fetch(): FetchResult {
        val (mime, bytes) = decodeDataUrl(data.dataUrl)
        return SourceFetchResult(ImageSource(Buffer().write(bytes), FileSystem.SYSTEM), mime, DataSource.MEMORY)
    }

    class Factory : Fetcher.Factory<EmbeddedCover> {
        override fun create(data: EmbeddedCover, options: Options, imageLoader: ImageLoader): Fetcher = EmbeddedCoverFetcher(data)
    }
}

/** A `data:` URL's type and bytes (base64, as the core sends pictures). */
private fun decodeDataUrl(url: String): Pair<String?, ByteArray> {
    val comma = url.indexOf(',')
    val mime = url.substring(5, url.indexOf(';').takeIf { it in 5 until comma } ?: comma).ifEmpty { null }
    return mime to Base64.decode(url.substring(comma + 1), Base64.DEFAULT)
}

/**
 * A network entry's picture: asked of the core once per session, then kept (the pictures as they
 * came, up to [NetworkArtFetcher.KEEP] bytes, the oldest going first; Coil's memory cache keeps
 * the decoded ones it has room for). One with no picture is not asked for again.
 */
private class NetworkArtFetcher(private val data: NetworkArt, private val api: PlayerApi) : Fetcher {
    override suspend fun fetch(): FetchResult {
        val (mime, bytes) = kept(data.url) ?: run {
            if (data.url in none) throw FileNotFoundException("no picture at ${data.url}")
            val answer = api.networkArt(data.url)
            if (answer == null) {
                none.add(data.url)
                throw FileNotFoundException("no picture at ${data.url}")
            }
            decodeDataUrl(answer).also { keep(data.url, it) }
        }
        return SourceFetchResult(ImageSource(Buffer().write(bytes), FileSystem.SYSTEM), mime, DataSource.MEMORY)
    }

    class Factory(private val api: PlayerApi) : Fetcher.Factory<NetworkArt> {
        override fun create(data: NetworkArt, options: Options, imageLoader: ImageLoader): Fetcher = NetworkArtFetcher(data, api)
    }

    companion object {
        /** The pictures kept for the session, at most this many bytes. */
        private const val KEEP = 24L shl 20

        private val pictures = object : LinkedHashMap<String, Pair<String?, ByteArray>>(64, 0.75f, true) {}
        private var bytes = 0L
        private val none: MutableSet<String> = java.util.concurrent.ConcurrentHashMap.newKeySet()

        private fun kept(url: String): Pair<String?, ByteArray>? = synchronized(pictures) { pictures[url] }

        private fun keep(url: String, picture: Pair<String?, ByteArray>) = synchronized(pictures) {
            pictures.put(url, picture)?.let { bytes -= it.second.size }
            bytes += picture.second.size
            val oldest = pictures.entries.iterator()
            while (bytes > KEEP && oldest.hasNext()) {
                val e = oldest.next()
                if (e.key == url) continue
                bytes -= e.value.second.size
                oldest.remove()
            }
        }
    }
}
