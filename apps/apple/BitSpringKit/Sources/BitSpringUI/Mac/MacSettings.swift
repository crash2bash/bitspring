#if os(macOS)
import BitSpringModel
import SwiftUI

/// Settings on the Mac (no mock: derived from the popovers'): a sheet of its own on the window,
/// the heading and a close key, then the groups as plain sections between hairlines, each
/// switch and choice as Enhancers has them. Playback (the short fades, crossfades between albums
/// with their length, folders playing on, playing when headphones are connected), appearance (the
/// language, the window's layout, star ratings), the network (lyrics from LRCLIB, the phone
/// remote), and about (the version, the website, the licences).
struct MacSettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let store = model.store
        let more = model.settingsStore
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(s.t("settings.label"))
                    .font(Web.font(.displaySemibold, 24))
                    .foregroundStyle(Web.porcelain)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                GlassKey(height: 30, padding: 12, action: { dismiss() }) {
                    Text(s.t("q.close")).font(Web.font(.medium, 13)).foregroundStyle(Web.porcelain)
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 6)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Group {
                            SectionTitle(s.t("settings.playback")).id("playback")
                            PopSwitchLine(title: s.t("settings.fades"), help: s.t("settings.fadesHelp"), isOn: store.fades) { store.setFades($0) }
                            SignalNote(s.t("settings.fadesSignal")).padding(.top, 8)
                            MacCrossfade().padding(.top, 14)
                            PopSwitchLine(title: s.t("settings.folderPlayOn"), help: s.t("settings.folderPlayOnHelp"), isOn: store.folderPlayOn) { store.switchFolderPlayOn($0) }
                                .padding(.top, 14)
                            PopSwitchLine(title: s.t("settings.playOnPlug"), help: s.t("settings.playOnPlugHelp"), isOn: store.playOnPlug) { store.switchPlayOnPlug($0) }
                                .padding(.top, 14)
                        }
                        PopRule()
                        Group {
                            SectionTitle(s.t("settings.appearance")).id("appearance")
                            MacLanguage()
                            MacLayoutChoice().padding(.top, 14)
                            PopSwitchLine(title: s.t("settings.ratings"), help: s.t("settings.ratingsHelp"), isOn: model.library.ratingsShown) { model.library.ratingsShown = $0 }
                                .padding(.top, 14)
                            MacLibraryTabs().padding(.top, 18)
                        }
                        PopRule()
                        Group {
                            SectionTitle(s.t("settings.network")).id("network")
                            PopSwitchLine(title: s.t("lyrics.setting"), help: s.t("lyrics.settingHelp"), isOn: more.lyricsOnline) { more.lyricsOnline = $0 }
                            if more.options.hasRemote, more.remote != nil {
                                MacRemote().padding(.top, 14)
                            }
                        }
                        // All the settings to a file, and back (none in the stand-in, which keeps none).
                        if model.dataFolder != nil {
                            PopRule()
                            MacBackup()
                        }
                        PopRule()
                        MacAbout().id("about")
                    }
                    .padding(EdgeInsets(top: 8, leading: 24, bottom: 24, trailing: 24))
                }
                .scrollBounceBehavior(.basedOnSize)
                .task {
                    guard let part = model.sheetScroll else { return }
                    try? await Task.sleep(for: .milliseconds(500))
                    proxy.scrollTo(part, anchor: .top)
                    model.sheetScroll = nil
                }
            }
        }
        .frame(width: 540, height: 640)
        .background(Web.ground)
        .presentationBackground(Web.ground)
        .onDisappear { more.remoteFresh = false }
    }
}

/// A group's name: Barlow Semi Condensed 600, 17, 12 over what is in it.
private struct SectionTitle: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(Web.font(.displaySemibold, 17))
            .foregroundStyle(Web.mist)
            .padding(.bottom, 12)
            .accessibilityAddTraits(.isHeader)
    }
}

/// What a switch leaves alone, by the brass lamp of the untouched signal.
private struct SignalNote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(Web.brass)
                .frame(width: 7, height: 7)
                .boxShadows(Circle(), [.outer(0, 0, 8, 0, Web.brass.opacity(0.7))])
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                .accessibilityHidden(true)
            Text(text)
                .font(Web.font(.regular, 12.5))
                .foregroundStyle(Web.porcelain)
                .cssLines(12.5, 1.4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Crossfades where the album changes: the switch, what it leaves alone, its length while on.
private struct MacCrossfade: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var length: Double?

    var body: some View {
        let store = model.store
        let len = length ?? Crossfade.length(kept: store.crossfade)
        VStack(alignment: .leading, spacing: 0) {
            PopSwitchLine(title: s.t("settings.crossfade"), help: s.t("settings.crossfadeHelp"), isOn: store.crossfade > 0) { on in
                store.setCrossfade(on ? len : 0)
            }
            SignalNote(s.t("settings.crossfadeSignal")).padding(.top, 8)
            if store.crossfade > 0 {
                HStack(spacing: 12) {
                    Text(s.t("settings.crossfadeLength"))
                        .font(Web.font(.medium, 14))
                        .foregroundStyle(Web.porcelain)
                    PopSeg(label: s.t("settings.crossfadeLength"), choices: Crossfade.lengths, selection: store.crossfade, name: { s.t("settings.crossfadeSecs", ["n": s.num($0)]) }) { secs in
                        length = secs
                        store.setCrossfade(secs)
                    }
                }
                .padding(.top, 12)
                .transition(.popPart)
            }
        }
        // The length comes with crossfades switched on, and goes with them.
        .animation(Motion.content, value: store.crossfade > 0)
    }
}

/// The language: the system's for the app, or one of the UI's, each in its own words.
private struct MacLanguage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let pref = model.settings.string("language", UiLocale.auto)
        let system = UiLocale.pick(model.systemTags)
        let rows: [(code: String, name: String)] = [(UiLocale.auto, s.t("settings.system", ["name": system.name]))] + UiLocale.all.map { ($0.code, $0.name) }
        HStack(spacing: 12) {
            PopHeading(s.t("settings.language"))
            Spacer(minLength: 0)
            GlassMenuKey(height: 32, padding: 14) {
                Picker(s.t("settings.language"), selection: Binding(get: { pref }, set: { model.settings.put("language", $0) })) {
                    ForEach(rows, id: \.code) { row in
                        Text(row.name).tag(row.code)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 8) {
                    Text(rows.first { $0.code == pref }?.name ?? pref)
                        .font(Web.font(.regular, 13.5))
                        .foregroundStyle(Web.porcelain)
                    SVGIcon(layers: WebIcon.Mock.order, box: CGSize(width: 16, height: 16), width: 12)
                        .foregroundStyle(Web.mist)
                }
            }
            .accessibilityLabel(s.t("settings.language"))
        }
    }
}

/// The library's tabs, a row each: its switch (the last one shown stays) and the keys that move
/// it up or down.
private struct MacLibraryTabs: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        let tabs = library.tabs
        let last = tabs.filter(\.shown).count == 1
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                PopHeading(s.t("settings.libTabs"))
                Spacer(minLength: 0)
                if tabs != libTabs([]) {
                    GlassKey(height: 26, padding: 11, action: { withAnimation(Motion.content) { library.resetTabs() } }) {
                        Text(s.t("settings.libTabsReset")).font(Web.font(.medium, 12.5)).foregroundStyle(Web.porcelain)
                    }
                }
            }
            .frame(height: 26)
            PopHint(s.t("settings.libTabsHelp")).padding(.top, 3)
            VStack(spacing: 0) {
                ForEach(Array(tabs.enumerated()), id: \.element.id) { i, tab in
                    let name = s.t("lib.\(tab.view.rawValue)")
                    HStack(spacing: 4) {
                        Text(name)
                            .font(Web.font(.regular, 14))
                            .foregroundStyle(tab.shown ? Web.porcelain : Web.mockMistDim)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityHidden(true)
                        arrow("chevron.up", s.t("settings.libTabUp", ["name": name]), enabled: i > 0) { library.move(tab: tab.view, by: -1) }
                        arrow("chevron.down", s.t("settings.libTabDown", ["name": name]), enabled: i < tabs.count - 1) { library.move(tab: tab.view, by: 1) }
                        WebSwitch(label: name, isOn: tab.shown, enabled: !(tab.shown && last)) { on in
                            withAnimation(Motion.content) { library.show(tab: tab.view, on) }
                        }
                        .padding(.leading, 10)
                    }
                    .frame(height: 38)
                    .overlay(alignment: .top) {
                        if i > 0 { Rectangle().fill(Web.hairline).frame(height: 1) }
                    }
                }
            }
            .padding(.top, 8)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(s.t("settings.libTabs"))
    }

    private func arrow(_ symbol: String, _ label: String, enabled: Bool, move: @escaping () -> Void) -> some View {
        Button { withAnimation(Motion.content) { move() } } label: {
            Hovering { over in
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(enabled ? (over ? Web.porcelain : Web.mist) : Web.mockMistDim.opacity(0.4))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.white.opacity(over && enabled ? 0.07 : 0)))
                    .contentShape(Circle())
            }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The window's layout (``MacLayout``), as the design draws it: two cards side by side (16
/// apart), each a little picture of its layout over the playing cover, 118 high; the one in
/// use ringed in brass, a radio dot and its name under each; under both, what the chosen one
/// means. The window changes at once.
private struct MacLayoutChoice: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let now = MacLayout.current(model.settings)
        let cover = model.store.now == nil ? nil : model.cover
        VStack(alignment: .leading, spacing: 0) {
            PopHeading(s.t("settings.layout"))
            HStack(alignment: .top, spacing: 16) {
                card(.cover, title: s.t("settings.layoutCover"), help: s.t("settings.layoutCoverHelp"), now: now, cover: cover)
                card(.side, title: s.t("settings.layoutSide"), help: s.t("settings.layoutSideHelp"), now: now, cover: cover)
            }
            .padding(.top, 10)
            Text(s.t(now == .side ? "settings.layoutSideHelp" : "settings.layoutCoverHelp"))
                .font(Web.font(.regular, 13))
                .lineSpacing(13 * 0.45 / 2)
                .foregroundStyle(Web.mist)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 12)
                .contentTransition(.opacity)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
    }

    private func card(_ layout: MacLayout, title: String, help: String, now: MacLayout, cover: CGImage?) -> some View {
        let on = now == layout
        return Button { if !on { pick(layout) } } label: {
            VStack(alignment: .leading, spacing: 8) {
                MacLayoutPicture(layout: layout, cover: cover)
                    .frame(height: 118)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .circular))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .circular)
                            .strokeBorder(on ? Web.brass : Color.white.opacity(0.13), lineWidth: on ? 2 : 1)
                    }
                HStack(spacing: 8) {
                    Circle()
                        .strokeBorder(on ? Web.brass : Web.mockMistDim, lineWidth: on ? 4 : 1.5)
                        .frame(width: 14, height: 14)
                    Text(title)
                        .font(Web.font(on ? .semibold : .regular, 14))
                        .foregroundStyle(Web.porcelain)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
            .animation(Motion.control, value: on)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint(help)
        .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
    }

    private func pick(_ layout: MacLayout) {
        withAnimation(MacMotion.or(Motion.content, reduceMotion)) {
            model.settings.put(MacLayout.key, layout.rawValue)
        }
    }
}

/// A layout in small (the design's Settings cards): the cover blurred and darkened as the
/// backdrop, and over it, for the large cover, the cover at the left with the play ring under
/// it, the title, the signal card and the queue beside; for the queue beside, the queue's pane
/// at the left, the cover small with the title, the signal card under them, the play ring under
/// that. Without a cover, the page's own blues.
private struct MacLayoutPicture: View {
    let layout: MacLayout
    let cover: CGImage?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack(alignment: .topLeading) {
                Color(hex: 0x091015)
                backdrop(w, h)
                if layout == .cover {
                    art(70, radius: 6).offset(x: 10, y: 12)
                    bar(60, 6, Web.porcelain).offset(x: 90, y: 14)
                    readout(w - 100, 36).offset(x: 90, y: 26)
                    panel(w - 100, h - 78).offset(x: 90, y: 68)
                    ring(22).offset(x: 33, y: 88)
                } else {
                    panel(50, h - 14).offset(x: 6, y: 8)
                    bar(40, 8, Color.white.opacity(0.18)).offset(x: 11, y: 18)
                    art(30, radius: 4).offset(x: 66, y: 10)
                    bar(50, 6, Web.porcelain).offset(x: 104, y: 18)
                    readout(w - 74, 40).offset(x: 66, y: 48)
                    ring(18).offset(x: 66 + (w - 74) / 2 - 9, y: 94)
                }
            }
            .frame(width: w, height: h, alignment: .topLeading)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func backdrop(_ w: CGFloat, _ h: CGFloat) -> some View {
        if let cover {
            Image(decorative: cover, scale: 1)
                .resizable()
                .scaledToFill()
                .frame(width: w * 1.4, height: h * 1.4)
                .blur(radius: 18)
                .colorMultiply(Color(white: 0.55))
                .offset(x: -w * 0.2, y: -h * 0.2)
        } else {
            RadialGradient(colors: [Color(hex: 0x2B3D63), Color(hex: 0x091015)], center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: max(w, h) * 0.8)
        }
    }

    @ViewBuilder
    private func art(_ side: CGFloat, radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        Group {
            if let cover {
                Image(decorative: cover, scale: 1).resizable().scaledToFill()
            } else {
                Color.white.opacity(0.1)
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .shadow(color: .black.opacity(0.4), radius: 7, y: 6)
    }

    private func bar(_ w: CGFloat, _ h: CGFloat, _ colour: Color) -> some View {
        RoundedRectangle(cornerRadius: 3, style: .circular).fill(colour).frame(width: w, height: h)
    }

    private func readout(_ w: CGFloat, _ h: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .circular)
        return shape
            .fill(Color(.sRGB, red: 20 / 255, green: 28 / 255, blue: 36 / 255, opacity: 0.4))
            .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
            .overlay(alignment: .top) {
                // (The lit rim: a hairline of light along the top.)
                Rectangle().fill(Color.white.opacity(0.3)).frame(height: 1).padding(.horizontal, 6).padding(.top, 1)
            }
            .frame(width: max(0, w), height: h)
    }

    private func panel(_ w: CGFloat, _ h: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .circular)
        return shape
            .fill(Color(.sRGB, red: 14 / 255, green: 20 / 255, blue: 26 / 255, opacity: 0.3))
            .overlay(shape.strokeBorder(Color.white.opacity(0.13), lineWidth: 1))
            .frame(width: max(0, w), height: max(0, h))
    }

    private func ring(_ side: CGFloat) -> some View {
        Circle()
            .fill(Web.brass.opacity(0.15))
            .overlay(Circle().strokeBorder(Web.brass, lineWidth: 1.5))
            .frame(width: side, height: side)
    }
}

/// The phone remote (the Mac's): the switch, why it didn't start, and while it is on, where a
/// phone finds it; switched on a moment ago, the code large, to scan now.
private struct MacRemote: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let more = model.settingsStore
        if let r = more.remote {
            let on = r.enabled && r.url != nil
            VStack(alignment: .leading, spacing: 8) {
                PopSwitchLine(title: s.t("remote.setting"), help: s.t("remote.help"), isOn: r.enabled) { more.setRemote($0) }
                if let error = r.error {
                    PopHint(s.t("remote.failed", ["error": error]), color: Web.alarm)
                }
                if on && !more.remoteFresh {
                    PopHint(s.t("remote.where"), color: Web.porcelain)
                }
                if on {
                    Text(.init("\(s.t("remote.api")) [\(s.t("remote.apiLink"))](https://bitspring.app/api/)"))
                        .font(Web.font(.regular, 12.5))
                        .foregroundStyle(Web.mist)
                        .tint(Web.porcelain)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if on, more.remoteFresh, let url = r.url {
                    RemotePairing(url: url, qr: r.qr.flatMap { QrCode(svg: $0) }, large: true)
                        .transition(.popPart)
                }
            }
            .animation(Motion.content, value: on)
            .animation(Motion.content, value: r.error)
        }
    }
}

/// All the settings to a file (Android's Settings › Backup), and back: a restore starts the
/// app again to put them in place (``SettingsBackupFlow``).
private struct MacBackup: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var flow = SettingsBackupFlow()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle(s.t("settings.backup"))
            PopHint(s.t("settings.backupSaveHelp"))
            HStack(spacing: 10) {
                PopKey(s.t("settings.backupSave")) { flow.save(model) }
                PopKey(s.t("settings.backupRestore")) {
                    flow.note = nil
                    flow.opening = true
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 10)
            .disabled(flow.busy)
            if let note = flow.note {
                PopHint(note.text(s), color: note.failed ? Web.alarm : Web.mist)
                    .textSelection(.enabled)
                    .padding(.top, 10)
                    .transition(.popPart)
            }
        }
        .animation(Motion.content, value: flow.note)
        .modifier(BackupPanels(flow: flow))
    }
}

/// The version, the website, the licences (the app's, the fonts', the headphone profiles', the
/// third-party notices).
private struct MacAbout: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var shown: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle(s.t("settings.about"))
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: "BitSpring")
                    .font(Web.font(.displaySemibold, 16))
                    .foregroundStyle(Web.porcelain)
                Text(model.version)
                    .font(Web.font(.regular, 13.5, num: true))
                    .foregroundStyle(Web.mist)
                Spacer(minLength: 0)
                page("bitspring.app", "https://bitspring.app")
                page(s.t("about.privacy"), "https://bitspring.app/privacy/").padding(.leading, 8)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(s.t("upd.version", ["version": model.version]))
            VStack(alignment: .leading, spacing: 8) {
                Text(s.t("native.licences"))
                    .font(Web.font(.medium, 14))
                    .foregroundStyle(Web.porcelain)
                PopHint(s.t("native.licenceApp"))
                Link(destination: URL(string: "https://github.com/crash2bash/bitspring/blob/main/LICENSE")!) {
                    Text(verbatim: "GNU GPL v3").font(Web.font(.medium, 13)).foregroundStyle(Web.porcelain).underline()
                }
                PopHint(s.t("native.licenceFonts")).padding(.top, 4)
                ForEach(["Barlow-OFL", "BarlowSemiCondensed-OFL"], id: \.self) { file in
                    DisclosureGroup(isExpanded: Binding(get: { shown == file }, set: { shown = $0 ? file : nil })) {
                        Text(BrandFonts.licence(file) ?? "")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Web.mist)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .environment(\.layoutDirection, .leftToRight)
                    } label: {
                        Text(file == "Barlow-OFL" ? "Barlow" : "Barlow Semi Condensed")
                            .font(Web.font(.regular, 13.5))
                            .foregroundStyle(Web.porcelain)
                    }
                    .tint(Web.mist)
                }
                PopHint(s.t("eq.hpCredit")).padding(.top, 4)
                // The third-party notices the bundle carries (WavPack's DSD decoder, AutoEQ).
                if let notices = BrandFonts.notices() {
                    DisclosureGroup(isExpanded: Binding(get: { shown == "NOTICE" }, set: { shown = $0 ? "NOTICE" : nil })) {
                        Text(verbatim: notices)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Web.mist)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .environment(\.layoutDirection, .leftToRight)
                    } label: {
                        Text(verbatim: "NOTICE: WavPack, AutoEQ")
                            .font(Web.font(.regular, 13.5))
                            .foregroundStyle(Web.porcelain)
                    }
                    .tint(Web.mist)
                    .padding(.top, 4)
                }
            }
            .padding(.top, 16)
        }
    }

    /// A page of the website, opened in the browser.
    private func page(_ title: String, _ address: String) -> some View {
        Link(destination: URL(string: address)!) {
            HStack(spacing: 6) {
                Text(title).font(Web.font(.medium, 13.5))
                SVGIcon(layers: [WebIcon.Layer(d: "M6 14L14 6M8 6h6v6", stroke: 1.5, cap: .round, join: .round)], box: CGSize(width: 20, height: 20), width: 12)
            }
            .foregroundStyle(Web.porcelain)
        }
    }
}
#endif
