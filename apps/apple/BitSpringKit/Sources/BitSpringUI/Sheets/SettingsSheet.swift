import BitSpringModel
import SwiftUI

/// Settings (Settings.svelte): playback (the short fades, crossfades between albums), appearance
/// (the language, star ratings), the network (lyrics from LRCLIB; the phone remote on the Mac),
/// and about (the version, the website, the licences). The web UI's look switch is not here:
/// the Apple app has one look. Nothing about updates either: the App Store does the updating
/// (`update_check` answers `enabled: false`, and the web UI then shows nothing of it too).
struct SettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let pref = model.settings.string("language", UiLocale.auto)
        let system = UiLocale.pick(model.systemTags)
        let current = pref == UiLocale.auto ? s.t("settings.system", ["name": system.name]) : (UiLocale.all.first { $0.code == pref }?.name ?? pref)
        let store = model.store
        let more = model.settingsStore
        SheetFrame(title: s.t("settings.label")) {
            ScrollViewReader { proxy in
            Form {
                Section {
                    SwitchRow(title: s.t("settings.fades"), help: s.t("settings.fadesHelp"), isOn: store.fades) { store.setFades($0) }
                        .id("playback")
                    // The brass lamp is the app's mark for an untouched signal: here it says what
                    // this switch leaves alone.
                    SignalLine(text: s.t("settings.fadesSignal"))
                    CrossfadeRows()
                    SwitchRow(title: s.t("settings.folderPlayOn"), help: s.t("settings.folderPlayOnHelp"), isOn: store.folderPlayOn) { store.switchFolderPlayOn($0) }
                } header: {
                    header("settings.playback")
                }
                Section {
                    NavigationLink {
                        LanguageList()
                    } label: {
                        LabeledContent {
                            Text(current).font(BrandType.bodyLarge).foregroundStyle(Palette.mist)
                        } label: {
                            Text(s.t("settings.language")).font(BrandType.bodyLarge).foregroundStyle(Palette.on)
                        }
                    }
                    NavigationLink {
                        LibraryTabsPage()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.t("settings.libTabs")).font(BrandType.bodyLarge).foregroundStyle(Palette.on)
                            Text(s.list(model.library.tabs.filter(\.shown).map { s.t("lib.\($0.view.rawValue)") }))
                                .font(BrandType.small)
                                .foregroundStyle(Palette.mist)
                        }
                    }
                    .id("appearance")
                    // The stars in the library's track lists and in their menus (`ratings`).
                    SwitchRow(title: s.t("settings.ratings"), help: s.t("settings.ratingsHelp"), isOn: model.library.ratingsShown) { model.library.ratingsShown = $0 }
                } header: {
                    header("settings.appearance")
                }
                Section {
                    SwitchRow(title: s.t("lyrics.setting"), help: s.t("lyrics.settingHelp"), isOn: more.lyricsOnline) { more.lyricsOnline = $0 }
                        .id("network")
                    if more.options.hasRemote, more.remote != nil {
                        RemoteRows()
                    }
                } header: {
                    header("settings.network")
                }
                // All the settings to a file, and back (none in the stand-in, which keeps none).
                if model.dataFolder != nil {
                    BackupSection()
                }
                Section {
                    LabeledContent {
                        Text(model.version).font(BrandType.bodyLarge).foregroundStyle(Palette.mist)
                    } label: {
                        Text("BitSpring").font(BrandType.bodyLarge).foregroundStyle(Palette.on)
                    }
                    .id("about")
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(s.t("upd.version", ["version": model.version]))
                    WebLink(title: "bitspring.app", address: "https://bitspring.app")
                    WebLink(title: s.t("about.privacy"), address: "https://bitspring.app/privacy/")
                    NavigationLink {
                        LicencesPage()
                    } label: {
                        Text(s.t("native.licences")).font(BrandType.bodyLarge).foregroundStyle(Palette.on)
                    }
                } header: {
                    header("settings.about")
                }
            }
            .formStyle(.grouped)
            .task {
                guard let part = model.sheetScroll else { return }
                try? await Task.sleep(for: .milliseconds(600))
                proxy.scrollTo(part, anchor: .top)
                model.sheetScroll = nil
            }
            }
            // The code shown large once, to scan at once; after that it lives under the phone
            // in the header.
            .onDisappear { more.remoteFresh = false }
        }
    }

    private func header(_ key: String) -> some View {
        Text(s.t(key)).font(BrandType.section).foregroundStyle(Palette.mist).textCase(nil)
    }
}

/// What a switch leaves alone, under the app's lamp for an untouched signal.
private struct SignalLine: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Circle()
                .fill(Palette.brass)
                .frame(width: 7, height: 7)
                .shadow(color: Palette.brass.opacity(0.6), radius: 4)
                .accessibilityHidden(true)
            Text(text)
                .font(BrandType.body)
                .foregroundStyle(Palette.on)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Crossfades where the album changes: the switch, what it leaves alone, and its length while on.
private struct CrossfadeRows: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    /// The length last picked: what the switch brings back.
    @State private var length: Double?

    var body: some View {
        let store = model.store
        let len = length ?? Crossfade.length(kept: store.crossfade)
        SwitchRow(title: s.t("settings.crossfade"), help: s.t("settings.crossfadeHelp"), isOn: store.crossfade > 0) { on in
            store.setCrossfade(on ? len : 0)
        }
        SignalLine(text: s.t("settings.crossfadeSignal"))
        if store.crossfade > 0 {
            VStack(alignment: .leading, spacing: 8) {
                Text(s.t("settings.crossfadeLength")).font(BrandType.labelLarge).foregroundStyle(Palette.on)
                ChoiceRow(label: s.t("settings.crossfadeLength"), choices: Crossfade.lengths, selection: store.crossfade, name: { s.t("settings.crossfadeSecs", ["n": s.num($0)]) }) { secs in
                    length = secs
                    store.setCrossfade(secs)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

/// The phone remote (the Mac's): the switch, why it didn't start, and while it is on, where a
/// phone finds it. Switched on a moment ago, the code large, to scan now.
private struct RemoteRows: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.openURL) private var openURL

    var body: some View {
        let more = model.settingsStore
        if let r = more.remote {
            let on = r.enabled && r.url != nil
            VStack(alignment: .leading, spacing: 6) {
                SwitchRow(title: s.t("remote.setting"), help: s.t("remote.help"), isOn: r.enabled) { more.setRemote($0) }
                if let error = r.error {
                    HelpText(s.t("remote.failed", ["error": error]), color: Palette.alarm)
                }
                if on && !more.remoteFresh {
                    HelpText(s.t("remote.where"), color: Palette.on)
                }
                if on {
                    // "How the API works", in the browser.
                    Text(.init("\(s.t("remote.api")) [\(s.t("remote.apiLink"))](https://bitspring.app/api/)"))
                        .font(BrandType.body)
                        .foregroundStyle(Palette.mist)
                        .tint(Palette.on)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if on, more.remoteFresh, let url = r.url {
                RemotePairing(url: url, qr: r.qr.flatMap { QrCode(svg: $0) }, large: true)
            }
        }
    }
}

/// The remote's way in: the code to scan, the same address in words, and a new address.
struct RemotePairing: View {
    let url: String
    let qr: QrCode?
    var large = false
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 18) { code; address }
            VStack(alignment: .leading, spacing: 14) { code; address }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder private var code: some View {
        if let qr {
            QrView(code: qr)
                .frame(width: large ? 224 : 200, height: large ? 224 : 200)
                .accessibilityLabel(s.t("remote.scan"))
        }
    }

    private var address: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(s.t("remote.scan")).font(BrandType.labelLarge).foregroundStyle(Palette.on)
                .fixedSize(horizontal: false, vertical: true)
            Text(url)
                .font(BrandType.body)
                .foregroundStyle(Palette.on)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                // An address reads left to right in every language.
                .environment(\.layoutDirection, .leftToRight)
            Button(s.t("remote.newAddress")) { model.settingsStore.newRemoteAddress() }
                .font(BrandType.labelLarge)
                .glassButton()
                .tint(Palette.porcelain)
            HelpText(s.t("remote.newHelp"))
            if large { HelpText(s.t("remote.where")) }
        }
        .frame(minWidth: 0, maxWidth: 360, alignment: .leading)
    }
}

/// A QR code as the core made it: dark modules on white, with its own quiet zone.
struct QrView: View {
    let code: QrCode

    var body: some View {
        Canvas { context, size in
            let unit = min(size.width, size.height) / CGFloat(code.size)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            var dark = Path()
            for m in code.dark {
                dark.addRect(CGRect(x: CGFloat(m.x) * unit, y: CGFloat(m.y) * unit, width: CGFloat(m.width) * unit, height: CGFloat(m.height) * unit))
            }
            context.fill(dark, with: .color(.black))
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        // A code reads the same in every language: never mirrored.
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// The languages, each in its own words and its own direction; "System" follows the system's
/// language for the app.
private struct LanguageList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let pref = model.settings.string("language", UiLocale.auto)
        let system = UiLocale.pick(model.systemTags)
        let rows: [(code: String, name: String, rtl: Bool)] =
            [(UiLocale.auto, s.t("settings.system", ["name": system.name]), s.locale.rtl)]
            + UiLocale.all.map { ($0.code, $0.name, $0.rtl) }
        List {
            ForEach(rows, id: \.code) { row in
                Button { model.settings.put("language", row.code) } label: {
                    HStack {
                        Text(row.name)
                            .font(BrandType.bodyLarge)
                            .foregroundStyle(Palette.on)
                            // Each name in its own direction: العربية reads right to left in an English list.
                            .environment(\.layoutDirection, row.rtl ? .rightToLeft : .leftToRight)
                        Spacer()
                        if row.code == pref {
                            Image(systemName: "checkmark").foregroundStyle(Palette.on)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(row.code == pref ? .isSelected : [])
            }
        }
        .scrollContentBackground(.hidden)
        .sheetGround(presentation: false)
        .navigationTitle(s.t("settings.language"))
    }
}

/// A page of the website, opened in the browser.
private struct WebLink: View {
    let title: String
    let address: String

    var body: some View {
        Link(destination: URL(string: address)!) {
            HStack {
                Text(title).font(BrandType.bodyLarge)
                Spacer()
                Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold))
            }
            .foregroundStyle(Palette.on)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
    }
}

/// The library's tabs: each shown or hidden by its switch (the last one shown stays), dragged
/// into the listener's order by its handle; VoiceOver moves one up or down by its actions.
private struct LibraryTabsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        let tabs = library.tabs
        let last = tabs.filter(\.shown).count == 1
        List {
            Section {
                ForEach(tabs) { tab in
                    let name = s.t("lib.\(tab.view.rawValue)")
                    Toggle(isOn: Binding(get: { tab.shown }, set: { on in withAnimation(Motion.content) { library.show(tab: tab.view, on) } })) {
                        Text(name).font(BrandType.bodyLarge).foregroundStyle(Palette.on)
                    }
                    .tint(Palette.brass)
                    .disabled(tab.shown && last)
                    .accessibilityAction(named: Text(s.t("settings.libTabUp", ["name": name]))) { library.move(tab: tab.view, by: -1) }
                    .accessibilityAction(named: Text(s.t("settings.libTabDown", ["name": name]))) { library.move(tab: tab.view, by: 1) }
                }
                .onMove { from, to in
                    guard let i = from.first else { return }
                    library.move(tab: tabs[i].view, by: (to > i ? to - 1 : to) - i)
                }
            } header: {
                Text(s.t("settings.libTabsHelp"))
                    .font(BrandType.body)
                    .foregroundStyle(Palette.mist)
                    .textCase(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 8)
            }
            Section {
                Button(s.t("settings.libTabsReset")) { withAnimation(Motion.content) { library.resetTabs() } }
                    .font(BrandType.bodyLarge)
                    .disabled(tabs == libTabs([]))
            }
        }
        #if os(iOS)
        // (The handles are always there: nothing else is edited on this page.)
        .environment(\.editMode, .constant(.active))
        #endif
        .scrollContentBackground(.hidden)
        .sheetGround(presentation: false)
        .navigationTitle(s.t("settings.libTabs"))
    }
}

/// The licences: the app's own (GNU GPL v3, as the repository has it; versions before were
/// MIT), the fonts it carries (SIL Open Font License, their text as it comes with them), the
/// headphone profiles' credit, and the
/// NOTICE the bundle carries (the third-party notices: WavPack's DSD decoder, AutoEQ).
private struct LicencesPage: View {
    @Environment(\.strings) private var s
    @State private var shown: String?

    var body: some View {
        Form {
            Section {
                Text(s.t("native.licenceApp"))
                    .font(BrandType.bodyLarge)
                    .foregroundStyle(Palette.on)
                    .fixedSize(horizontal: false, vertical: true)
                Link(destination: URL(string: "https://github.com/crash2bash/bitspring/blob/main/LICENSE")!) {
                    HStack {
                        Text(verbatim: "GNU GPL v3").font(BrandType.bodyLarge)
                        Spacer()
                        Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold))
                    }
                    .foregroundStyle(Palette.on)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
            } header: {
                Text("BitSpring").font(BrandType.section).foregroundStyle(Palette.mist).textCase(nil)
            }
            Section {
                Text(s.t("native.licenceFonts"))
                    .font(BrandType.bodyLarge)
                    .foregroundStyle(Palette.on)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(["Barlow-OFL", "BarlowSemiCondensed-OFL"], id: \.self) { file in
                    DisclosureGroup(isExpanded: Binding(get: { shown == file }, set: { shown = $0 ? file : nil })) {
                        Text(BrandFonts.licence(file) ?? "")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(Palette.mist)
                            .textSelection(.enabled)
                            .environment(\.layoutDirection, .leftToRight)
                    } label: {
                        Text(file == "Barlow-OFL" ? "Barlow" : "Barlow Semi Condensed")
                            .font(BrandType.bodyLarge)
                            .foregroundStyle(Palette.on)
                    }
                }
            } header: {
                Text("SIL Open Font License 1.1").font(BrandType.section).foregroundStyle(Palette.mist).textCase(nil)
            }
            Section {
                Text(s.t("eq.hpCredit"))
                    .font(BrandType.body)
                    .foregroundStyle(Palette.mist)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("AutoEQ").font(BrandType.section).foregroundStyle(Palette.mist).textCase(nil)
            }
            if let notices = BrandFonts.notices() {
                Section {
                    DisclosureGroup(isExpanded: Binding(get: { shown == "NOTICE" }, set: { shown = $0 ? "NOTICE" : nil })) {
                        Text(verbatim: notices)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(Palette.mist)
                            .textSelection(.enabled)
                            .environment(\.layoutDirection, .leftToRight)
                    } label: {
                        Text(verbatim: "WavPack, AutoEQ").font(BrandType.bodyLarge).foregroundStyle(Palette.on)
                    }
                } header: {
                    Text(verbatim: "NOTICE").font(BrandType.section).foregroundStyle(Palette.mist).textCase(nil)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .sheetGround(presentation: false)
        .navigationTitle(s.t("native.licences"))
    }
}
