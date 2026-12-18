package dev.local.hifi.core

/**
 * Outputs coming and going on Android (headphones pulled out, Bluetooth ones put in their case
 * and taken out again), as PlayerState follows them: what plays on an output that goes pauses
 * rather than going on from the speaker, and the output is picked again once it is back.
 */
internal object OutputsGone {
    /** The picked output [selected], listed [before] and not [after]: it went. Not a network
     *  player (it answers a few seconds after start-up, and comes and goes from the list). */
    fun gone(before: List<Device>, after: List<Device>, selected: String): Device? =
        before.find { it.uid == selected }?.takeIf { d -> !d.network && after.none { it.uid == d.uid } }

    /**
     * The output left behind (by its settings key: Android gives it a new id at every
     * connection) listed again, while [standIn], the default that took its place, is still
     * [selected]: it is the one to pick again. Null while it isn't back, or once another output
     * was picked meanwhile. [stayed]: the outputs under the same key that were still there when
     * it went (two headphones of one model): none of them is the one back.
     */
    fun back(after: List<Device>, leftBehind: String?, standIn: String?, selected: String, stayed: Set<String> = emptySet()): Device? {
        if (leftBehind == null || selected != standIn) return null
        return after.find { it.key == leftBehind && it.uid !in stayed }
    }

    /**
     * Android's "becoming noisy" (sound about to go to the speaker) pauses what plays on
     * output [d]: one of Android's own. Not a network player, nor a USB DAC our own driver
     * plays now ([driverPlays]): Android's routing isn't theirs (a DAC unplugged pauses by
     * itself). One the driver was refused plays through Android, and pauses.
     */
    fun noisyPauses(d: Device?, driverPlays: Boolean): Boolean =
        d != null && !d.network && !(d.transport == "Usb" && driverPlays)
}
