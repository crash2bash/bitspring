package dev.local.hifi.core

import android.icu.text.Collator
import android.icu.text.RuleBasedCollator
import android.icu.util.ULocale

/**
 * The UI language's order from Android's ICU, set as the web's `Intl.Collator(tag, { numeric:
 * true, sensitivity: "base" })`. A collator is not to be shared between threads: each job makes
 * its own (making one is cheap).
 */
class IcuOrder(tag: String) : TextOrder {
    private val collator: Collator = Collator.getInstance(ULocale.forLanguageTag(tag)).apply {
        strength = Collator.PRIMARY
        (this as? RuleBasedCollator)?.setNumericCollation(true)
    }

    override fun key(text: String): SortKey = SortKey(collator.getCollationKey(text).toByteArray())

    override fun compare(a: String, b: String): Int = collator.compare(a, b)
}
