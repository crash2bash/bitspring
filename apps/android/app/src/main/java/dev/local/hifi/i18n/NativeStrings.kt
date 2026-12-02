package dev.local.hifi.i18n

/**
 * Strings only the native app has, until they join the shared dictionaries
 * (apps/desktop/src/lib/locales). A key found in a dictionary wins over this table, so moving a
 * string there needs no change here beyond deleting its line.
 */
internal val NATIVE_STRINGS: Map<String, String> = mapOf(
    // The Material 3 look; the glass one is the existing "settings.lookGlass".
    "settings.lookMaterial" to "Material",
)
