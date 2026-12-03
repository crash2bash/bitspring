package dev.local.hifi.i18n

/**
 * Strings only the native app has, until they join the shared dictionaries
 * (apps/desktop/src/lib/locales), by language code; a language without its own falls back to
 * English. A key found in a dictionary wins over this table, so moving a string there needs no
 * change here beyond deleting its lines.
 */
internal val NATIVE_STRINGS: Map<String, Map<String, String>> = mapOf(
    "en" to mapOf(
        // The Material 3 look; the glass one is the existing "settings.lookGlass".
        "settings.lookMaterial" to "Material",
        // "Bit-perfect for USB DACs" is on, but Android's access to the DAC was refused or never
        // answered: our driver can't play it (UsbAudio.requestPermission).
        "usb.noAccess" to "BitSpring has no access to {device}, so sound goes through Android's mixer.",
        "usb.askAgainHelp" to "Android will ask once more whether BitSpring may use it.",
        "usb.askAgain" to "Ask again",
        // A screen reader's actions on a band of the equalizer's curve (the web's Shift+arrows).
        "eq.a11y.freqUp" to "Higher frequency",
        "eq.a11y.freqDown" to "Lower frequency",
    ),
    "ru" to mapOf(
        "usb.noAccess" to "У BitSpring нет доступа к {device}, поэтому звук идёт через микшер Android.",
        "usb.askAgainHelp" to "Android ещё раз спросит, можно ли BitSpring им пользоваться.",
        "usb.askAgain" to "Спросить снова",
        "eq.a11y.freqUp" to "Выше по частоте",
        "eq.a11y.freqDown" to "Ниже по частоте",
    ),
)
