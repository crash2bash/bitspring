package dev.local.hifi.ui.eq

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.core.EngineError
import dev.local.hifi.core.HP_LIMIT
import dev.local.hifi.core.HeadphoneModel
import dev.local.hifi.core.Measure
import dev.local.hifi.core.builtInModels
import dev.local.hifi.core.catalogModels
import dev.local.hifi.core.engineError
import dev.local.hifi.core.errorText
import dev.local.hifi.core.matchModels
import dev.local.hifi.core.matchPieces
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.FieldBox
import dev.local.hifi.ui.components.FullSheet
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.QuietLink
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Type
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

private enum class Catalog { Loading, Ready, Failed }

/**
 * The headphone profiles (HeadphonePicker.svelte) over the whole screen: the built-in popular
 * models at once, AutoEQ's whole catalog as it downloads (the core's own monthly request), a
 * search where every typed word must be in the name ("hd600" finds "HD 600"), and for a model
 * measured by several people the choice of measurement, the most careful rig first. The picked
 * profile becomes a preset that plays on the picked output.
 */
@Composable
fun HeadphonePickerSheet(state: EqualizerState) {
    val s = LocalStrings.current
    val initial = state.picking
    FullSheet(initial != null, s.t("eq.hpTitle"), onClose = { state.picking = null }) {
        Picker(state, initial.orEmpty())
    }
}

@Composable
private fun ColumnScope.Picker(state: EqualizerState, initial: String) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val scope = rememberCoroutineScope()
    var models by remember { mutableStateOf<List<HeadphoneModel>>(emptyList()) }
    var popular by remember { mutableStateOf<Set<String>>(emptySet()) }
    var catalog by remember { mutableStateOf(Catalog.Loading) }
    var catalogError by remember { mutableStateOf<EngineError?>(null) }
    // Only the start: from then on the field is the listener's.
    var query by remember { mutableStateOf(initial) }
    var chosen by remember { mutableStateOf<HeadphoneModel?>(null) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<EngineError?>(null) }
    val focus = remember { FocusRequester() }

    fun loadCatalog(refresh: Boolean) {
        scope.launch {
            catalog = Catalog.Loading
            catalogError = null
            try {
                val all = state.catalog(refresh)
                models = catalogModels(all, models, popular)
                catalog = Catalog.Ready
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                catalog = Catalog.Failed
                catalogError = engineError(e)
            }
        }
    }

    LaunchedEffect(Unit) {
        try {
            val built = state.headphones()
            popular = built.map { it.name }.toSet()
            if (catalog != Catalog.Ready) models = builtInModels(built)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = engineError(e)
        }
        loadCatalog(false)
    }

    fun pick(m: HeadphoneModel, measure: Measure) {
        if (busy) return
        busy = true
        error = null
        scope.launch {
            try {
                state.afterImport(state.addHeadphone(m.name, measure.index, measure.source), s)
                state.picking = null
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = engineError(e)
            } finally {
                busy = false
            }
        }
    }

    val matches = remember(models, query) { matchModels(models, query) }
    val ch = chosen
    // Back from the choice of measurement goes to the list, not out.
    BackHandler(enabled = ch != null) { chosen = null }

    Column(Modifier.weight(1f).padding(horizontal = 16.dp)) {
        if (ch != null) {
            Row(Modifier.fillMaxWidth().padding(bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(44.dp).clip(CircleShape).clickable(role = Role.Button) { chosen = null }, contentAlignment = Alignment.Center) {
                    Ic(R.drawable.ic_arrow_back, c.on, size = 22.dp, label = s.t("eq.hpBack"))
                }
                Column(Modifier.padding(start = 8.dp)) {
                    Text(ch.name, style = Type.section, color = c.on)
                    Text(s.t("eq.hpWhich"), style = Type.small, color = c.mist, modifier = Modifier.padding(top = 2.dp))
                }
            }
            LazyColumn(Modifier.weight(1f), contentPadding = PaddingValues(bottom = 8.dp)) {
                itemsIndexed(ch.measures) { i, ms ->
                    ListRow(enabled = !busy, onClick = { pick(ch, ms) }) {
                        Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                            Text(ms.source, style = Type.bodyLarge, color = c.on)
                            if (i == 0) {
                                Text(
                                    s.t("eq.hpBest"),
                                    style = Type.caption,
                                    color = c.on,
                                    modifier = Modifier.padding(start = 8.dp).border(1.dp, c.mist, RoundedCornerShape(6.dp)).padding(horizontal = 6.dp, vertical = 1.dp),
                                )
                            }
                        }
                        ms.rig?.let { Text(it, style = Type.small, color = c.mist, modifier = Modifier.padding(start = 12.dp)) }
                    }
                }
            }
        } else {
            FieldBox(
                query,
                { query = it },
                placeholder = if (catalog == Catalog.Ready) s.t("eq.hpSearchAll", "n" to s.num(models.size)) else s.t("eq.hpSearch"),
                leading = R.drawable.ic_search,
                clearLabel = s.t("q.close"),
                imeAction = ImeAction.Search,
                focus = focus,
            )
            Row(Modifier.fillMaxWidth().padding(top = 10.dp, bottom = 6.dp).semantics { liveRegion = LiveRegionMode.Polite }) {
                val status = when {
                    query.isBlank() -> s.t("eq.hpPopular")
                    matches.size > HP_LIMIT -> s.t("eq.hpFirst", "n" to s.num(HP_LIMIT), "total" to s.num(matches.size))
                    matches.isNotEmpty() -> s.tn("eq.hpFound", matches.size)
                    else -> ""
                }
                Text(status, style = Type.small, color = c.mist, modifier = Modifier.weight(1f))
                if (catalog == Catalog.Loading) Text(s.t("eq.hpLoading"), style = Type.small, color = c.mistDim, modifier = Modifier.padding(start = 12.dp))
            }
            // Above the list, where it is seen (the list may be long).
            if (catalog == Catalog.Failed) {
                Column(Modifier.padding(bottom = 8.dp).semantics { liveRegion = LiveRegionMode.Polite }) {
                    Text(s.t("eq.hpOffline"), style = Type.body, color = c.on)
                    catalogError?.let { Text(s.errorText(it), style = Type.small, color = c.mistDim, modifier = Modifier.padding(top = 4.dp)) }
                    QuietLink(s.t("eq.hpRetry"), { loadCatalog(true) })
                }
            }
            LazyColumn(Modifier.weight(1f), contentPadding = PaddingValues(bottom = 8.dp)) {
                itemsIndexed(matches.take(HP_LIMIT), key = { _, m -> m.name }) { _, m ->
                    ListRow(enabled = !busy, onClick = {
                        if (m.measures.size == 1) pick(m, m.measures[0]) else chosen = m
                    }) {
                        val name = buildAnnotatedString {
                            for ((text, hit) in matchPieces(m.name, query)) {
                                if (hit) withStyle(SpanStyle(fontWeight = FontWeight.SemiBold)) { append(text) } else append(text)
                            }
                        }
                        Text(name, style = Type.bodyLarge, color = c.on, modifier = Modifier.weight(1f))
                        Text(
                            if (m.measures.size > 1) s.tn("eq.hpMeasures", m.measures.size) else m.measures.firstOrNull()?.source.orEmpty(),
                            style = Type.small,
                            color = c.mist,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.padding(start = 12.dp),
                        )
                    }
                }
                if (query.isNotBlank() && matches.isEmpty()) {
                    item {
                        Text(
                            s.sentences(s.t("eq.hpNone", "q" to query.trim()), if (catalog != Catalog.Ready) s.t("eq.hpNoneOffline") else null),
                            style = Type.body,
                            color = c.mist,
                            modifier = Modifier.padding(vertical = 12.dp),
                        )
                    }
                }
            }
            // The search is typed into at once, as on the web.
            LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
        }
        error?.let { Text(s.errorText(it), style = Type.body, color = c.alarm, modifier = Modifier.padding(vertical = 6.dp).semantics { liveRegion = LiveRegionMode.Assertive }) }
        HorizontalDivider(color = c.outline)
        Row(Modifier.fillMaxWidth().padding(top = 8.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(s.t("eq.hpCredit"), style = Type.caption, color = c.mist, modifier = Modifier.weight(1f))
            QuietLink(s.t("eq.cancel"), { state.picking = null })
        }
    }
}

/** A row of the picker's list: the width of the sheet, a hairline under it. */
@Composable
private fun ListRow(enabled: Boolean, onClick: () -> Unit, content: @Composable androidx.compose.foundation.layout.RowScope.() -> Unit) {
    val c = LocalTokens.current.colors
    Column {
        Row(
            Modifier.fillMaxWidth().heightIn(min = 52.dp).clip(RoundedCornerShape(12.dp))
                .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
                .alpha(if (enabled) 1f else 0.5f)
                .padding(horizontal = 8.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            content = content,
        )
        HorizontalDivider(color = c.outline.copy(alpha = 0.6f))
    }
}
