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
        val url = data.dataUrl
        val comma = url.indexOf(',')
        val mime = url.substring(5, url.indexOf(';').takeIf { it in 5 until comma } ?: comma).ifEmpty { null }
        val bytes = Base64.decode(url.substring(comma + 1), Base64.DEFAULT)
        return SourceFetchResult(ImageSource(Buffer().write(bytes), FileSystem.SYSTEM), mime, DataSource.MEMORY)
    }

    class Factory : Fetcher.Factory<EmbeddedCover> {
        override fun create(data: EmbeddedCover, options: Options, imageLoader: ImageLoader): Fetcher = EmbeddedCoverFetcher(data)
    }
}
