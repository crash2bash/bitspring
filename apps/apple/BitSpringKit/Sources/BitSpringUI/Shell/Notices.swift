import BitSpringModel
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The notices over the bottom of every tab, one at a time, the one that matters more first
/// (+page.svelte): a crash report of an earlier run, else the headphone hint. (No update notice:
/// the App Store does the updating.)
struct Notices: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 8) {
            if let said = model.playlists.said {
                SaidNotice(said: said)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if model.settingsStore.crashReport != nil {
                CrashNotice()
            } else if let hint = model.store.eqHint {
                EqHintNotice(headphones: hint)
            }
        }
        #if os(iOS)
        .animation(Motion.content, value: model.playlists.said)
        #else
        .animation(.easeOut(duration: 0.2), value: model.playlists.said)
        #endif
    }
}

/// What the playlist picker just did ("Added to “Late night”"), for a moment (picker.svelte.ts's
/// `say`).
private struct SaidNotice: View {
    let said: PlaylistSaid
    @Environment(\.strings) private var s

    var body: some View {
        let (key, name) = said.words
        Text(s.t(key, ["name": name]))
            .font(BrandType.labelLarge)
            .foregroundStyle(Palette.on)
            .lineLimit(2)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .glassPane(in: Capsule())
            .accessibilityAddTraits(.isStaticText)
            .onAppear {
                #if os(iOS)
                UIAccessibility.post(notification: .announcement, argument: s.t(key, ["name": name]))
                #endif
            }
    }
}

/// A notice's panel: the signal-free porcelain dot, the head, what follows.
private struct NoticePanel<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle()
                    .fill(Palette.porcelain)
                    .frame(width: 7, height: 7)
                    .shadow(color: Palette.porcelain.opacity(0.35), radius: 4)
                    .accessibilityHidden(true)
                Text(title)
                    .font(BrandType.labelLarge)
                    .foregroundStyle(Palette.on)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
        }
        .padding(16)
        .frame(maxWidth: 460, alignment: .leading)
        .glassPane(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

/// An offer, never more (EqHint.svelte): the picked Bluetooth output looks like headphones there
/// are correction profiles for, and its EQ was never set up. "Choose" opens the Equalizer.
private struct EqHintNotice: View {
    let headphones: String
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        NoticePanel(title: s.t("eqHint.text", ["model": headphones])) {
            Group {
                #if os(iOS)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { actions }
                    VStack(alignment: .leading, spacing: 8) { actions }
                }
                #else
                HStack(spacing: 8) { actions }
                #endif
            }
            .font(BrandType.labelLarge)
            .tint(Palette.porcelain)
        }
        .accessibilityLabel(s.t("eq.hpTitle"))
    }

    @ViewBuilder private var actions: some View {
        Button {
            model.store.dismissEqHint(model.store.selectedKey)
            model.eqPick = headphones
            model.sheet = nil
            model.tab = .eq
        } label: {
            Text(s.t("eqHint.pick")).foregroundStyle(Palette.ink)
        }
        .glassButton(prominent: true)
        Button(s.t("eqHint.dismiss")) { model.store.dismissEqHint(model.store.selectedKey) }
            .glassButton()
    }

}

/// A report of an earlier run's error, kept on this device (CrashNotice.svelte): what it holds
/// and doesn't, the text itself on demand, and the three ways out: copy it, open an issue on
/// GitHub (where it can be pasted), or delete it.
private struct CrashNotice: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var shown = false
    @State private var copied = false

    /// Where a report can go, if the user decides to send it. Nothing is put in the address:
    /// they paste the text themselves.
    private static let issues = URL(string: "https://github.com/crash2bash/bitspring/issues/new")!

    var body: some View {
        let report = model.settingsStore.crashReport ?? ""
        NoticePanel(title: s.t("crash.title")) {
            HelpText(s.t("crash.sub"))
            Button(s.t(shown ? "crash.hide" : "crash.show")) { shown.toggle() }
                .font(BrandType.labelLarge)
                .tint(Palette.on)
                .frame(minHeight: 44)
            if shown {
                ScrollView {
                    Text(report)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(Palette.on)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        // A report is code and English: left to right in every language.
                        .environment(\.layoutDirection, .leftToRight)
                }
                .frame(maxHeight: 180)
                .background(Palette.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons(report) }
                VStack(alignment: .leading, spacing: 8) { buttons(report) }
            }
            .font(BrandType.labelLarge)
            .tint(Palette.porcelain)
        }
    }

    @ViewBuilder private func buttons(_ report: String) -> some View {
        Button {
            Clipboard.copy(report)
            copied = true
        } label: {
            Text(s.t(copied ? "eq.copied" : "crash.copy")).foregroundStyle(Palette.ink)
        }
        .glassButton(prominent: true)
        Link(s.t("crash.github"), destination: Self.issues)
            .glassButton()
        Button(s.t("crash.delete")) { model.settingsStore.dismissCrash() }
            .glassButton()
    }
}

/// The system's clipboard.
enum Clipboard {
    static func copy(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}
