package dev.local.hifi.core

import kotlinx.serialization.Serializable

// Where listening stopped, kept across the end of the session, the end of the process, a reboot
// and an update (ResumeStore), and offered back at the next start without a sound: the queue
// shows, the Player shows its track paused at the place, and nothing is loaded in the engine
// until Play. The rules here are pure; PlayerState applies them.

/**
 * The remembered place as it is kept: the queue in play order ([paths]) with each entry's place
 * in the order it was added in ([straight], [nextPlace]: what switching shuffle off goes back
 * to, see QueueState), the entry listened to ([index]), how far into it ([position], seconds)
 * and how long it is ([duration], 0 when unknown), and when this was saved ([savedAt], unix ms).
 * [labels]: what the queue calls the entries the library may not know (streaming tracks,
 * playlist lines, CUE tracks), as Labels has them; [album] and [cover]: the current track's,
 * when the engine said them (a streaming track's cover is an address; embedded art isn't kept).
 */
@Serializable
data class SavedPlace(
    val paths: List<String>,
    val straight: List<Int> = emptyList(),
    val nextPlace: Int = 0,
    val index: Int = 0,
    val position: Double = 0.0,
    val duration: Double = 0.0,
    val savedAt: Long = 0,
    val labels: Map<String, SavedLabel> = emptyMap(),
    val album: String? = null,
    val cover: String? = null,
) {
    val queue: QueueState get() = QueueState(paths, index, straight, nextPlace)

    /**
     * Something a start can show, or null: an index inside the queue, an added order as long as
     * the queue (else the play order is taken for it), a position that is a number and not past
     * the end. A file is read back as it was written, but it may come from another version.
     */
    fun checked(): SavedPlace? {
        if (paths.isEmpty() || index !in paths.indices) return null
        val places = straight.takeIf { s -> s.size == paths.size && s.toSet().size == s.size && s.all { it >= 0 } }
        val d = duration.takeIf { it.isFinite() && it > 0 } ?: 0.0
        val p = position.takeIf { it.isFinite() && it > 0 }?.let { if (d > 0) it.coerceAtMost(d) else it } ?: 0.0
        return copy(
            straight = places ?: paths.indices.toList(),
            nextPlace = if (places != null) maxOf(nextPlace, (places.maxOrNull() ?: -1) + 1) else paths.size,
            position = p,
            duration = d,
        )
    }
}

@Serializable
data class SavedLabel(val title: String, val artist: String? = null, val album: String? = null, val duration: Double? = null)

/**
 * The few numbers that change while music plays, kept apart from the [SavedPlace] they go with
 * (`resume-position.json`): written every ten seconds, so a long queue isn't written again each
 * time. [of] is the [SavedPlace.savedAt] of the place they belong to; they count only for it.
 */
@Serializable
data class SavedPosition(val of: Long, val index: Int, val position: Double, val duration: Double = 0.0, val savedAt: Long = 0)

/** The place [place] with the position kept after it, when that one belongs to it. */
fun withPosition(place: SavedPlace, pos: SavedPosition?): SavedPlace =
    if (pos != null && pos.of == place.savedAt && pos.index == place.index && pos.savedAt >= place.savedAt) {
        place.copy(position = pos.position, duration = pos.duration.takeIf { it > 0 } ?: place.duration, savedAt = pos.savedAt)
    } else {
        place
    }

/**
 * The player waits to resume: the queue's entry [PlayerState.index] is shown as paused at
 * [position] (seconds) and nothing is loaded in the engine; Play starts it there. [duration]:
 * as it was known when saved (0: unknown, the library says it). [album] and [cover]: the
 * track's, when the library may not know it (see [SavedPlace]).
 */
data class Waiting(val position: Double, val duration: Double = 0.0, val album: String? = null, val cover: String? = null) {
    /** Seeking while waiting moves the place, and no more: not past the end of a track [length] long (0: unknown). */
    fun seek(seconds: Double, length: Double = duration): Waiting =
        copy(position = (seconds.takeIf { it.isFinite() } ?: 0.0).coerceIn(0.0, if (length > 0) length else Double.MAX_VALUE))

    companion object {
        /** Another entry of the queue is waiting now: from its start, known only by the library. */
        val START = Waiting(0.0)
    }
}

/** Where in the queue listening is, as it is kept: entry [index], [position] seconds into it. */
data class Spot(val index: Int, val position: Double, val duration: Double)

/**
 * The place to keep, from the player's state: null when there is nothing to resume (the queue
 * is empty). [waiting]: the player waits to resume (its place stays the place). [loaded]: the
 * engine has a track of the queue loaded ([position] and [duration] are its, the index the
 * queue's). [ended]: the queue played to its end (finished, or its player let go after that):
 * its first track from the start, not "nothing". Anything else (stopped, a track that didn't
 * start, the playing entry taken out of the queue) keeps the entry Play would start, from its
 * start: the queue's, else its first.
 */
fun spotToKeep(q: QueueState, waiting: Waiting?, loaded: Boolean, ended: Boolean, position: Double, duration: Double): Spot? {
    if (q.paths.isEmpty()) return null
    val i = q.index.takeIf { it in q.paths.indices }
    return when {
        waiting != null && i != null -> Spot(i, waiting.position, waiting.duration)
        ended -> Spot(0, 0.0, 0.0)
        loaded && i != null -> Spot(i, position.takeIf { it.isFinite() && it > 0 } ?: 0.0, duration.takeIf { it.isFinite() && it > 0 } ?: 0.0)
        else -> Spot(i ?: 0, 0.0, 0.0)
    }
}

/**
 * Whether the remembered entry [path] can still play: a streaming track when the build has
 * streaming and its service is signed in ([signedIn]: the services that are); a track on the
 * network always (whether its server is on is found out when it plays, and said then); a file
 * when the library lists it ([known]) or it is still there ([exists]: whether a path is a file,
 * asked only for the others: the library may be one scan behind, either way). A track inside an
 * archive is there while its archive is.
 */
fun stillThere(path: String, known: Set<String>, signedIn: Set<String>, exists: (String) -> Boolean): Boolean {
    serviceOf(path)?.let { return it in signedIn }
    if (isNetworkPath(path)) return true
    return path in known || exists(filePath(path)) || archivesOf(path).any(exists)
}

/** What is left of a remembered queue after [dropGone]: the queue and the waiting place. */
data class Kept(val queue: QueueState, val waiting: Waiting)

/**
 * The remembered queue [q] without the entries [keep] says are gone, quietly. The waiting entry
 * still there stays it, at its place; gone, the next one still there takes its place from its
 * start (past the end, the queue's first one left). Null when nothing is left to resume.
 */
fun dropGone(q: QueueState, waiting: Waiting, keep: (String) -> Boolean): Kept? {
    val left = q.paths.indices.filter { keep(q.paths[it]) }
    if (left.isEmpty()) return null
    if (left.size == q.paths.size) return Kept(q, waiting)
    val queue = q.copy(paths = left.map { q.paths[it] }, straight = left.map { q.straight.getOrElse(it) { i -> i } })
    val same = left.indexOf(q.index)
    if (same >= 0) return Kept(queue.copy(index = same), waiting)
    val after = left.indexOfFirst { it > q.index }
    return Kept(queue.copy(index = if (after >= 0) after else 0), Waiting.START)
}

/**
 * What a key does while the player waits to resume: start entry [index] (through the usual
 * start, with its loading and its errors) [at] seconds in; or, with no [index], move the place
 * to [at] and no more, without a sound.
 */
data class WaitingMove(val index: Int?, val at: Double)

/** Play: the entry waited at, at the place. Null: no entry to start. */
fun waitingPlay(q: QueueState, waiting: Waiting): WaitingMove? =
    if (q.index in q.paths.indices) WaitingMove(q.index, waiting.position) else null

/** Next: the entry after, from its start (the first after the last one, with the queue on repeat). Null: none. */
fun waitingNext(q: QueueState, repeat: String): WaitingMove? = when {
    q.index < q.paths.size - 1 -> WaitingMove(q.index + 1, 0.0)
    repeat == "all" && q.paths.isNotEmpty() -> WaitingMove(0, 0.0)
    else -> null
}

/** Previous: the entry before, from its start (the last before the first one, with the queue on
 *  repeat); at the queue's first, the place goes back to its start. */
fun waitingPrev(q: QueueState, repeat: String): WaitingMove = when {
    q.index > 0 -> WaitingMove(q.index - 1, 0.0)
    repeat == "all" && q.paths.isNotEmpty() -> WaitingMove(q.paths.size - 1, 0.0)
    else -> WaitingMove(null, 0.0)
}

/**
 * Entry [removed] taken out of the queue while the player waits to resume it: the entry after it
 * waits in its place, from its start (the one before, when it was the last). [rest] is the queue
 * without it ([QueueState.removeAt]). Null when nothing is left.
 */
fun waitingAfterRemoval(rest: QueueState, removed: Int): QueueState? = when {
    rest.paths.isEmpty() -> null
    removed < rest.paths.size -> rest.copy(index = removed)
    else -> rest.copy(index = rest.paths.size - 1)
}
