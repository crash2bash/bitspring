import BitSpringModel
import SwiftUI

/// A sheet's frame: its title, a close button, and a solid ground (a sheet covering most of the
/// screen reads better solid than blurred, as Android found). Half height first on the iPhone,
/// a fixed size on the Mac. `path`: the pages pushed inside it (a sheet that walks into folders).
struct SheetFrame<Content: View>: View {
    let title: String
    var path: Binding<[String]> = .constant([])
    @ViewBuilder let content: Content
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        NavigationStack(path: path) {
            content
                .scrollContentBackground(.hidden)
                .navigationTitle(title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if #available(iOS 26, macOS 26, *) {
                            Button(role: .close) { model.sheet = nil }
                        } else {
                            Button(s.t("q.close")) { model.sheet = nil }
                        }
                    }
                }
        }
        .background(Palette.sheet)
        .presentationBackground(Palette.sheet)
        .presentationDetents([.medium, .large])
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 420, idealHeight: 520)
        #endif
    }
}

/// The outputs to play to (DevicePicker.svelte): the list, read again while the sheet is open,
/// the one picked marked with the signal's dot. On the Mac, network players in a group of their
/// own (looked for while the sheet is open), a network player's volume, and exclusive access;
/// on the iPhone (whose core has no network players), how its one output works. DoP where the
/// output takes it.
struct OutputSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.live) private var live

    var body: some View {
        let store = model.store
        let current = store.devices.first { $0.uid == store.selected }
        let local = store.devices.filter { !$0.network }
        let network = store.devices.filter(\.network)
        SheetFrame(title: s.t("dev.dialog")) {
            List {
                Section {
                    ForEach(local) { row($0) }
                } footer: {
                    if model.platform == .iPhone && current?.network != true {
                        Text(s.t("dev.iosNote")).font(BrandType.small).foregroundStyle(Palette.mist)
                    }
                }
                if model.platform == .mac {
                    Section {
                        if network.isEmpty {
                            Text(s.t("dev.networkSearching")).font(BrandType.body).foregroundStyle(Palette.mist)
                        } else {
                            ForEach(network) { row($0) }
                        }
                    } header: {
                        Text(s.t("dev.network")).font(BrandType.section).foregroundStyle(Palette.mist).textCase(nil)
                    }
                }
                if let current, current.network {
                    Section {
                        NetworkVolume(uid: current.uid)
                    } footer: {
                        Text(s.t("dev.networkHelp")).font(BrandType.small).foregroundStyle(Palette.mist)
                    }
                } else if model.platform == .mac {
                    Section {
                        Toggle(isOn: Binding(get: { store.exclusive }, set: { store.pickExclusive($0) })) {
                            option(s.t("dev.exclusive"), s.t("dev.exclusiveHelp"))
                        }
                        .toggleStyle(.switch)
                        .tint(Palette.porcelain)
                    }
                }
                if let current, let max = current.maxDop {
                    Section {
                        Toggle(isOn: Binding(get: { store.dop }, set: { store.setDop($0) })) {
                            option(s.t("dev.dop"), s.t("dev.dopHelp", ["device": s.deviceLabel(current.name), "max": String(max)]))
                        }
                        .toggleStyle(.switch)
                        .tint(Palette.porcelain)
                    }
                }
            }
            // Read again while open (a DAC plugged in or out shows up). On the Mac, network
            // players answer a few seconds after a search: every three seconds while open.
            .task {
                let mac = model.platform == .mac
                await store.refreshDevices(search: mac)
                while mac && !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3))
                    if Task.isCancelled { break }
                    await store.refreshDevices(search: true)
                }
            }
        }
    }

    private func row(_ device: Device) -> some View {
        DeviceRow(device: device, picked: device.uid == model.store.selected, dot: live.live) {
            model.store.pickDevice(device.uid)
            model.sheet = nil
        }
    }

    private func option(_ title: String, _ help: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(BrandType.bodyLarge).foregroundStyle(Palette.on)
            Text(help).font(BrandType.body).foregroundStyle(Palette.mist)
        }
    }
}

/// A network player's own volume (0...100), when it has one: read when the sheet opens, set as
/// the slider moves (a little after, so a drag isn't a flood of requests).
private struct NetworkVolume: View {
    let uid: String
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var level: Double?
    @State private var sending: Task<Void, Never>?

    var body: some View {
        Group {
            if let level {
                LabeledContent {
                    Text(s.num(Int(level.rounded()))).font(BrandType.figures).foregroundStyle(Palette.mist)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(s.t("dev.volume")).font(BrandType.bodyLarge).foregroundStyle(Palette.on)
                        Slider(value: Binding(get: { level }, set: set), in: 0...100, step: 1)
                            .accessibilityLabel(s.t("dev.volume"))
                    }
                }
            }
        }
        .task(id: uid) {
            level = await model.store.outputVolume(uid).map { Double($0.level) }
        }
    }

    private func set(_ v: Double) {
        level = v
        sending?.cancel()
        let store = model.store
        sending = Task {
            try? await Task.sleep(for: .milliseconds(120))
            if !Task.isCancelled { store.setOutputVolume(uid, Int(v.rounded())) }
        }
    }
}

private struct DeviceRow: View {
    let device: Device
    let picked: Bool
    let dot: Color
    let pick: () -> Void
    @Environment(\.strings) private var s

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 14) {
                Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(picked ? Palette.on : Palette.mist)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(device.isDefault ? s.t("dev.default", ["name": s.deviceLabel(device.name)]) : s.deviceLabel(device.name))
                            .font(BrandType.bodyLarge)
                            .foregroundStyle(Palette.on)
                        if picked { Circle().fill(dot).frame(width: 8, height: 8) }
                    }
                    Text(details)
                        .font(BrandType.body)
                        .foregroundStyle(Palette.mist)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    private var details: String {
        let upTo = device.rates.max().map { s.t("dev.upTo", ["rate": s.khz($0)]) }
        let kind: [String?] = device.network ? [device.model, device.protocol, upTo] : [s.transportLabel(device.transport), upTo]
        return s.list(kind + [device.bitPerfectCapable ? nil : s.t("dev.noBitPerfect")])
    }
}

/// The sound processing of the output picked. Its controls come with a later stage; for now it
/// says how it works.
struct EnhancersSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let name = model.store.deviceName
        SheetFrame(title: s.t("enh.dialog")) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !name.isEmpty {
                        Text(s.t("enh.forDevice", ["device": s.deviceLabel(name)]))
                            .font(BrandType.label)
                            .foregroundStyle(Palette.mist)
                    }
                    Text(s.t("enh.perDevice"))
                        .font(BrandType.bodyLarge)
                        .foregroundStyle(Palette.on)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
        }
    }
}

/// Settings: the language (the system's, or one of the 24 by its own name), the library's star
/// ratings, the version, the website.
struct SettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let pref = model.settings.string("language", UiLocale.auto)
        let system = UiLocale.pick(model.systemTags)
        let current = pref == UiLocale.auto ? s.t("settings.system", ["name": system.name]) : (UiLocale.all.first { $0.code == pref }?.name ?? pref)
        SheetFrame(title: s.t("settings.label")) {
            Form {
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
                } header: {
                    Text(s.t("settings.appearance")).font(BrandType.section).foregroundStyle(Palette.mist).textCase(nil)
                }
                Section {
                    // The stars in the library's track lists and in their menus (`ratings`).
                    Toggle(isOn: Binding(get: { model.library.ratingsShown }, set: { model.library.ratingsShown = $0 })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(s.t("settings.ratings")).font(BrandType.bodyLarge).foregroundStyle(Palette.on)
                            Text(s.t("settings.ratingsHelp")).font(BrandType.body).foregroundStyle(Palette.mist)
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(Palette.porcelain)
                } header: {
                    Text(s.t("lib.label")).font(BrandType.section).foregroundStyle(Palette.mist).textCase(nil)
                }
                Section {
                    LabeledContent {
                        Text(model.version).font(BrandType.bodyLarge).foregroundStyle(Palette.mist)
                    } label: {
                        Text("BitSpring").font(BrandType.bodyLarge).foregroundStyle(Palette.on)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(s.t("upd.version", ["version": model.version]))
                    Link(destination: URL(string: "https://bitspring.app")!) {
                        HStack {
                            Text("bitspring.app").font(BrandType.bodyLarge)
                            Spacer()
                            Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold))
                        }
                        .foregroundStyle(Palette.on)
                    }
                } header: {
                    Text(s.t("settings.about")).font(BrandType.section).foregroundStyle(Palette.mist).textCase(nil)
                }
            }
            .formStyle(.grouped)
        }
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
        .navigationTitle(s.t("settings.language"))
    }
}
