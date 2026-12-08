#if os(macOS)
import BitSpringModel
import SwiftUI

/// Settings on the Mac (no mock: derived from the popovers'): a sheet of its own on the window,
/// the heading and a close key, then the groups as plain sections between hairlines, each
/// switch and choice as Enhancers has them. Playback (the short fades, crossfades between albums
/// with their length), appearance (the language, the window's layout, star ratings), the network (lyrics from LRCLIB,
/// the phone remote), and about (the version, the website, the licences).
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
                        }
                        PopRule()
                        Group {
                            SectionTitle(s.t("settings.appearance"))
                            MacLanguage()
                            MacLayoutChoice().padding(.top, 14)
                            PopSwitchLine(title: s.t("settings.ratings"), help: s.t("settings.ratingsHelp"), isOn: model.library.ratingsShown) { model.library.ratingsShown = $0 }
                                .padding(.top, 14)
                        }
                        PopRule()
                        Group {
                            SectionTitle(s.t("settings.network")).id("network")
                            PopSwitchLine(title: s.t("lyrics.setting"), help: s.t("lyrics.settingHelp"), isOn: more.lyricsOnline) { more.lyricsOnline = $0 }
                            if more.options.hasRemote, more.remote != nil {
                                MacRemote().padding(.top, 14)
                            }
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

/// The window's layout (``MacLayout``): the large cover, or the queue beside (the Tauri app's
/// glass look), each with what it means under it; the window changes at once.
private struct MacLayoutChoice: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let now = MacLayout.current(model.settings)
        VStack(alignment: .leading, spacing: 4) {
            PopHeading(s.t("settings.layout"))
                .padding(.bottom, 2)
            PopOption(title: s.t("settings.layoutCover"), detail: s.t("settings.layoutCoverHelp"), on: now == .cover) { pick(.cover) }
            PopOption(title: s.t("settings.layoutSide"), detail: s.t("settings.layoutSideHelp"), on: now == .side) { pick(.side) }
        }
        .accessibilityElement(children: .contain)
    }

    private func pick(_ layout: MacLayout) {
        withAnimation(MacMotion.or(Motion.content, reduceMotion)) {
            model.settings.put(MacLayout.key, layout.rawValue)
        }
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
                Link(destination: URL(string: "https://bitspring.app")!) {
                    HStack(spacing: 6) {
                        Text(verbatim: "bitspring.app").font(Web.font(.medium, 13.5))
                        SVGIcon(layers: [WebIcon.Layer(d: "M6 14L14 6M8 6h6v6", stroke: 1.5, cap: .round, join: .round)], box: CGSize(width: 20, height: 20), width: 12)
                    }
                    .foregroundStyle(Web.porcelain)
                }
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
}
#endif
