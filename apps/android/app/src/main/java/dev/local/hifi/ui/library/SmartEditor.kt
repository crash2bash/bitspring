package dev.local.hifi.ui.library

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MenuDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.local.hifi.R
import dev.local.hifi.core.MarksStore
import dev.local.hifi.core.Smart
import dev.local.hifi.core.SmartRule
import dev.local.hifi.i18n.LocalStrings
import dev.local.hifi.ui.components.ChipText
import dev.local.hifi.ui.components.FieldBox
import dev.local.hifi.ui.components.FullSheet
import dev.local.hifi.ui.components.Ic
import dev.local.hifi.ui.components.Segment
import dev.local.hifi.ui.components.SegmentedRow
import dev.local.hifi.ui.components.TickBox
import dev.local.hifi.ui.components.ToolChip
import dev.local.hifi.ui.components.sheetColor
import dev.local.hifi.ui.theme.LocalTokens
import dev.local.hifi.ui.theme.Look
import dev.local.hifi.ui.theme.Type

/**
 * A smart playlist's rules, over the whole screen (SmartEditor.svelte): the name, all or any of
 * the rules, each rule as field, condition and value (a value only where the field takes one),
 * the order and an optional limit. The stars are offered only where ratings are on (or a rule
 * already uses them). Save creates the playlist or changes its rules.
 */
@Composable
fun SmartEditorSheet(state: PlaylistsState, marks: MarksStore) {
    val s = LocalStrings.current
    val edit = state.smartEdit
    // (The last one stays drawn while the sheet slides away.)
    val shown = remember { arrayOfNulls<SmartEdit>(1) }
    if (edit != null) shown[0] = edit
    FullSheet(edit != null, s.t("sp.title"), onClose = { state.smartEdit = null }) {
        shown[0]?.let { e -> EditorBody(e, marks.ratings, onSave = state::saveSmart, onCancel = { state.smartEdit = null }) }
    }
}

@Composable
private fun androidx.compose.foundation.layout.ColumnScope.EditorBody(edit: SmartEdit, ratings: Boolean, onSave: (String, dev.local.hifi.core.SmartRules) -> Unit, onCancel: () -> Unit) {
    val s = LocalStrings.current
    val c = LocalTokens.current.colors
    val start = edit.rules
    var name by remember(edit) { mutableStateOf(edit.name) }
    var matchAll by remember(edit) { mutableStateOf(start?.matchAll ?: true) }
    val rules = remember(edit) { mutableStateListOf<SmartRule>().apply { addAll(start?.rules ?: listOf(Smart.NEW_RULE)) } }
    var sort by remember(edit) { mutableStateOf(start?.sort ?: "album") }
    var limited by remember(edit) { mutableStateOf(start?.limit != null) }
    var limit by remember(edit) { mutableStateOf((start?.limit ?: 100).toString()) }
    val fields = Smart.fields(ratings, rules)

    Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, bottom = 16.dp)) {
        Text(s.t("sp.note"), style = Type.body, color = c.mist)
        Caption(s.t("pl.name"), Modifier.padding(top = 18.dp))
        FieldBox(name, { name = it }, placeholder = s.t("sp.defaultName"), modifier = Modifier.semantics { contentDescription = s.t("pl.name") })

        Caption(s.t("sp.match"), Modifier.padding(top = 18.dp))
        SegmentedRow(
            listOf(Segment(true, s.t("sp.all")), Segment(false, s.t("sp.any"))),
            selected = matchAll,
            onSelect = { matchAll = it },
            modifier = Modifier.fillMaxWidth(),
            height = 44.dp,
        )

        Column(Modifier.padding(top = 14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            rules.forEachIndexed { i, r ->
                RuleCard(
                    r,
                    fields,
                    onChange = { rules[i] = it },
                    onRemove = { rules.removeAt(i) },
                )
            }
        }
        ToolChip(onClick = { rules.add(Smart.NEW_RULE) }, modifier = Modifier.padding(top = 12.dp)) {
            Ic(R.drawable.ic_add, c.mist, size = 18.dp)
            ChipText(s.t("sp.add"), false)
        }

        HorizontalDivider(Modifier.padding(top = 20.dp, bottom = 6.dp), color = c.outline.copy(alpha = 0.5f))
        Row(Modifier.fillMaxWidth().heightIn(min = 52.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(s.t("sp.sort"), style = Type.bodyLarge, color = c.on, modifier = Modifier.weight(1f))
            Choice(Smart.sorts(ratings, sort), sort, label = { s.t("sp.sort.$it") }, onPick = { sort = it }, a11y = s.t("sp.sort"))
        }
        Row(Modifier.fillMaxWidth().heightIn(min = 52.dp), verticalAlignment = Alignment.CenterVertically) {
            Row(
                Modifier.weight(1f).clip(RoundedCornerShape(12.dp)).toggleable(limited, role = Role.Checkbox) { limited = it }.padding(vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                TickBox(limited)
                Text(s.t("sp.limit"), style = Type.bodyLarge, color = c.on, modifier = Modifier.padding(start = 12.dp, end = 12.dp))
            }
            FieldBox(
                limit,
                {
                    limit = it.filter(Char::isDigit).take(6)
                    limited = true
                },
                placeholder = "100",
                modifier = Modifier.width(96.dp).alpha(if (limited) 1f else 0.45f).semantics { contentDescription = s.t("sp.limit") },
                keyboardType = KeyboardType.Number,
            )
        }
    }
    // The keys stay under the rules, however long the list grows.
    Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp, top = 8.dp, bottom = 16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        PillButton(s.t("pl.cancel"), primary = false, Modifier.weight(1f), onClick = onCancel)
        PillButton(s.t("tags.save"), primary = true, Modifier.weight(1f)) {
            onSave(name.trim().ifEmpty { s.t("sp.defaultName") }, Smart.toSave(matchAll, rules.toList(), sort, limited, limit.toDoubleOrNull()))
        }
    }
}

/** One rule: the field and the key that takes the rule out; the condition and the value under them. */
@Composable
private fun RuleCard(r: SmartRule, fields: List<String>, onChange: (SmartRule) -> Unit, onRemove: () -> Unit) {
    val s = LocalStrings.current
    val t = LocalTokens.current
    val c = t.colors
    val kind = Smart.kindOf(r.field)
    // Inside the opaque sheet: a tonal well in both looks (no glass on glass).
    val fill = if (t.look == Look.Glass) c.control else c.raised
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(20.dp)).background(fill).padding(start = 12.dp, end = 4.dp, top = 8.dp, bottom = 12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f)) {
                Choice(fields, r.field, label = { s.t("sp.f.$it") }, onPick = { onChange(Smart.withField(r, it)) }, a11y = s.t("sp.field"))
            }
            Box(
                Modifier.size(44.dp).clip(CircleShape).clickable(role = Role.Button, onClickLabel = s.t("sp.remove"), onClick = onRemove),
                contentAlignment = Alignment.Center,
            ) { Ic(R.drawable.ic_close, c.mist, size = 20.dp, label = s.t("sp.remove")) }
        }
        Row(Modifier.padding(top = 8.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Choice(Smart.OPS.getValue(kind), r.op, label = { s.t("sp.op.$it") }, onPick = { onChange(r.copy(op = it)) }, a11y = s.t("sp.condition"))
            when (kind) {
                Smart.Kind.Flag -> Unit
                Smart.Kind.Quality -> Choice(Smart.QUALITY, r.value, label = { s.t("sp.q.$it") }, onPick = { onChange(r.copy(value = it)) }, a11y = s.t("sp.value"))
                else -> FieldBox(
                    r.value,
                    { onChange(r.copy(value = it)) },
                    placeholder = "",
                    modifier = Modifier.weight(1f).semantics { contentDescription = s.t("sp.value") },
                    height = 40.dp,
                    keyboardType = if (kind == Smart.Kind.Text) KeyboardType.Unspecified else KeyboardType.Decimal,
                )
            }
        }
    }
}

@Composable
private fun Caption(text: String, modifier: Modifier = Modifier) {
    Text(text, style = Type.small, color = LocalTokens.current.colors.mist, modifier = modifier.padding(bottom = 8.dp, start = 4.dp))
}

/** A choice of a few: a chip saying the one chosen, which opens the others (the web's select). */
@Composable
private fun <T> Choice(options: List<T>, selected: T, label: (T) -> String, onPick: (T) -> Unit, a11y: String) {
    val c = LocalTokens.current.colors
    val focus = LocalFocusManager.current
    var open by remember { mutableStateOf(false) }
    Box {
        // (The keyboard goes: a field typed in before would take the focus back when the menu closes.)
        ToolChip(onClick = { focus.clearFocus(); open = true }, label = a11y) {
            Text(label(selected), style = Type.label, color = c.on, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
            Ic(R.drawable.ic_arrow_drop_down, c.mist, size = 20.dp)
        }
        DropdownMenu(open, onDismissRequest = { open = false }, containerColor = sheetColor(), shape = RoundedCornerShape(16.dp)) {
            options.forEach { o ->
                DropdownMenuItem(
                    text = { Text(label(o), style = Type.bodyLarge, color = c.on) },
                    onClick = {
                        open = false
                        onPick(o)
                    },
                    trailingIcon = if (o == selected) ({ Ic(R.drawable.ic_check, c.on, size = 18.dp) }) else null,
                    colors = MenuDefaults.itemColors(textColor = c.on),
                )
            }
        }
    }
}
