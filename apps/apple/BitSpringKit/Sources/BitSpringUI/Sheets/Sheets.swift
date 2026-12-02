import BitSpringModel
import SwiftUI

/// A sheet's frame: its title, a close button, and a solid ground (a sheet covering most of the
/// screen reads better solid than blurred, as Android found). Half height first on the iPhone,
/// a fixed size on the Mac.
private struct SheetFrame<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        NavigationStack {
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
/// the one picked marked with the signal's dot. On the Mac, exclusive access; on the iPhone,
/// how its one output works.
struct OutputSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.live) private var live

    var body: some View {
        let store = model.store
        SheetFrame(title: s.t("dev.dialog")) {
            List {
                Section {
                    ForEach(store.devices) { device in
                        DeviceRow(device: device, picked: device.uid == store.selected, dot: live.live) {
                            store.pickDevice(device.uid)
                            model.sheet = nil
                        }
                    }
                } footer: {
                    if model.platform == .iPhone {
                        Text(s.t("dev.iosNote")).font(BrandType.small).foregroundStyle(Palette.mist)
                    }
                }
                if model.platform == .mac {
                    Section {
                        Toggle(isOn: Binding(get: { store.exclusive }, set: { store.pickExclusive($0) })) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(s.t("dev.exclusive")).font(BrandType.bodyLarge).foregroundStyle(Palette.on)
                                Text(s.t("dev.exclusiveHelp")).font(BrandType.body).foregroundStyle(Palette.mist)
                            }
                        }
                        .toggleStyle(.switch)
                        .tint(Palette.porcelain)
                    }
                }
            }
            // Read again while open (a DAC plugged in or out shows up), every three seconds.
            .task {
                while !Task.isCancelled {
                    await store.refreshDevices()
                    try? await Task.sleep(for: .seconds(3))
                }
            }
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

/// Settings: the language (the system's, or one of the 24 by its own name), the version, the
/// website.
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
