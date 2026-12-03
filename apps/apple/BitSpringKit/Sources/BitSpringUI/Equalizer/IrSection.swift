import BitSpringModel
import SwiftUI
import UniformTypeIdentifiers

/// Convolution with an impulse response, under the equalizer (where the web UI has it): the
/// file loaded with what it is, and Remove; else Load. It is the picked output's processing
/// (`set_dsp`), applied after the EQ.
struct IrSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var picking = false

    var body: some View {
        let store = model.store
        VStack(alignment: .leading, spacing: 8) {
            Divider().overlay(Palette.outline)
            Text(s.t("eq.ir"))
                .font(BrandType.section)
                .foregroundStyle(Palette.on)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 6)
            if let ir = store.ir {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ir.name)
                            .font(BrandType.labelLarge)
                            .foregroundStyle(Palette.on)
                        Text(s.list(
                            s.t(ir.channels == 1 ? "eq.mono" : "eq.stereo"),
                            s.t("eq.seconds", ["s": s.num(ir.seconds, maxFraction: 2)]),
                            "\(s.num(ir.rate / 1000)) \(s.t("unit.khz"))"
                        ))
                        .font(BrandType.figures)
                        .foregroundStyle(Palette.mist)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    Button(s.t("eq.irRemove"), role: .destructive) { remove() }
                        .font(BrandType.labelLarge)
                        .tint(Palette.alarm)
                        .frame(minHeight: 44)
                }
            } else {
                Button { picking = true } label: {
                    Text(s.t("eq.irLoad"))
                        .font(BrandType.labelLarge)
                        .padding(.horizontal, 6)
                        .frame(minHeight: 32)
                }
                .glassButton()
                .tint(Palette.porcelain)
            }
            // A setting the core refused (an unreadable impulse response), in its words.
            if let error = store.error, error.key == "err.dsp" {
                Text(s.errorLine(error))
                    .font(BrandType.label)
                    .foregroundStyle(Palette.alarm)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HelpText(s.t("eq.irHelp"))
        }
        .padding(.top, 8)
        // (On a view of its own: the screen has open and save panels of its own.)
        .background {
            Color.clear
                .fileImporter(isPresented: $picking, allowedContentTypes: Self.types) { result in
                    guard case .success(let url) = result else { return }
                    use(url)
                }
                .modifier(FileDialogMessage(text: s.t("dialog.ir")))
        }
    }

    /// WAV, FLAC, AIFF and CAF: what the core reads an impulse response from.
    static let types: [UTType] = [.wav, .aiff] + ["flac", "caf"].compactMap { UTType(filenameExtension: $0) }

    private func remove() {
        var next = model.store.dsp
        next.convolution = nil
        let store = model.store
        Task { await store.applyDsp(next) }
    }

    /// Convolve with the file at `url`: on the iPhone a copy kept in the app's own folder (the
    /// picker's copy goes away), on the Mac the file where it is. A copy the core refused isn't
    /// kept.
    private func use(_ url: URL) {
        let store = model.store
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var path = url.path(percentEncoded: false)
        var copy: URL?
        if let folder = model.irFolder {
            let fm = FileManager.default
            let kept = folder.appending(path: url.lastPathComponent)
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                if fm.fileExists(atPath: kept.path(percentEncoded: false)) { try fm.removeItem(at: kept) }
                try fm.copyItem(at: url, to: kept)
                path = kept.path(percentEncoded: false)
                copy = kept
            } catch {
                store.failedToApply(error.localizedDescription)
                return
            }
        }
        var next = store.dsp
        next.convolution = path
        Task {
            await store.applyDsp(next)
            if let copy, store.dsp.convolution != path { try? FileManager.default.removeItem(at: copy) }
        }
    }
}

/// The open panel's message, where there is one (the Mac's names what to pick).
struct FileDialogMessage: ViewModifier {
    let text: String

    func body(content: Content) -> some View {
        #if os(macOS)
        if #available(macOS 15, *) {
            content.fileDialogMessage(text)
        } else {
            content
        }
        #else
        content
        #endif
    }
}
