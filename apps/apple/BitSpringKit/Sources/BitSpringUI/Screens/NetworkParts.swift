import BitSpringModel
import SwiftUI

// The Network section's parts that the iPhone and the Mac share: the pictures of its rows
// (asked of the core as they come into sight, kept for the session), the words for a server,
// and the form for a computer's address, user name and password.

/// A network entry's picture (an album's art, a folder's cover.jpg) at `side`: asked of the core
/// once it is in sight, the sign in its place until then (and where there is none).
struct NetArtView<Sign: View>: View {
    let art: String?
    let side: CGFloat
    var corner: CGFloat = 7
    @ViewBuilder let sign: Sign
    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var scale
    @State private var loaded: CGImage?
    @State private var loadedKey: String?

    var body: some View {
        let pixels = CoverCache.pixels(side, scale: scale)
        let key = art.map { "\(CoverCache.networkKey($0))/\(pixels)" }
        let image = art.flatMap { model.covers.cached(CoverCache.networkKey($0), pixels: pixels) }
            ?? (loadedKey == key ? loaded : nil)
        ZStack {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                sign
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .accessibilityHidden(true)
        // (A row out of sight drops its task: only the rows in sight ask.)
        .task(id: key) {
            guard let art, image == nil else { return }
            let got = await model.covers.loadNetwork(art, pixels: pixels)
            guard !Task.isCancelled, let got else { return }
            withAnimation(Motion.fade) {
                loaded = got
                loadedKey = key
            }
        }
    }
}

extension NetServer {
    /// Its sign: a media server's rack, a computer's drive on the network.
    var symbol: String { isShare ? "externaldrive.connected.to.line.below" : "server.rack" }
}

extension Strings {
    /// A server's line under its name: what it is, where it is (its model or address), and
    /// whether it is away.
    func netFacts(_ server: NetServer) -> String {
        list(
            t(server.isShare ? "net.computer" : "net.mediaServer"),
            server.detail.isEmpty || server.detail == server.name ? nil : server.detail,
            server.online ? nil : t("net.offline")
        )
    }

    /// A track's line under its title: whose, how long, in what.
    func netTrackFacts(_ entry: NetEntry) -> String {
        list(entry.artist.map(artistLabel), entry.duration.map { Format.clock($0) }, entry.format)
    }
}

/// The form for a computer with shared folders: its address (filled in where it asked for a
/// login), the user name and password (empty: as a guest), and, folded under them, the share
/// (for a server that doesn't list its shares) and a name to show. Connect checks it at once:
/// a wrong password is said here, the form left open.
struct NetworkForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @FocusState private var focus: Field?

    private enum Field { case host, user, password, share, name }

    var body: some View {
        @Bindable var network = model.network
        let title = network.form?.asked == true
            ? s.t("net.signInTitle", ["server": network.form?.name.isEmpty == false ? network.form?.name ?? "" : network.form?.host ?? ""])
            : s.t("net.add")
        let keys = [
            SheetKey(role: .cancel, label: s.t("pl.cancel")) { network.cancelForm() },
            SheetKey(role: .confirm, label: s.t(network.checking ? "net.checking" : "net.connect"), disabled: !(network.form?.ready ?? false) || network.checking) { network.submit() },
        ]
        frame(title: title, keys: keys) {
            Form {
                if network.form != nil {
                    let form = Binding(get: { network.form ?? NetForm(id: 0, asked: false) }, set: { network.form = $0 })
                    Section {
                        if network.form?.asked == false {
                            Text(s.t("net.formText"))
                                .foregroundStyle(Palette.mist)
                        }
                        field("net.address", text: form.host, prompt: s.t("net.addressHint"), at: .host)
                            .disabled(network.form?.asked == true)
                        field("net.user", text: form.user, at: .user)
                        secure(text: form.password)
                    } footer: {
                        Text(s.t("net.guestHint"))
                    }
                    Section {
                        field("net.share", text: form.share, prompt: s.t("net.shareHint"), at: .share)
                        field("net.name", text: form.name, prompt: s.t("net.optional"), at: .name)
                    }
                    if let error = network.formError {
                        Section {
                            Text(s.errorText(error))
                                .foregroundStyle(Palette.alarm)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(network.checking)
            .onSubmit { if network.form?.ready == true { network.submit() } }
            .onAppear { focus = network.form?.asked == true ? .user : .host }
        }
    }

    private func field(_ key: String, text: Binding<String>, prompt: String? = nil, at: Field) -> some View {
        TextField(s.t(key), text: text, prompt: prompt.map { Text($0) })
            .focused($focus, equals: at)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(at == .host ? .URL : .default)
            .textContentType(at == .user ? .username : nil)
            #endif
    }

    private func secure(text: Binding<String>) -> some View {
        SecureField(s.t("net.password"), text: text)
            .focused($focus, equals: .password)
            #if os(iOS)
            .textContentType(.password)
            #endif
    }

    @ViewBuilder
    private func frame(title: String, keys: [SheetKey], @ViewBuilder content: () -> some View) -> some View {
        #if os(macOS)
        MacSheetChrome(title: title, keys: keys) {
            content().scrollContentBackground(.hidden)
        }
        .frame(minWidth: 440, idealWidth: 500, minHeight: 400, idealHeight: 440)
        #else
        NavigationStack {
            content()
                .scrollContentBackground(.hidden)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { SheetKeys(keys: keys) }
        }
        .sheetGround()
        .interactiveDismissDisabled(model.network.checking)
        #endif
    }
}
