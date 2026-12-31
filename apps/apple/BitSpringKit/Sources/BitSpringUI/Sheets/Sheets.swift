import BitSpringModel
import SwiftUI

/// A key of a sheet's: Close or Cancel, or what the sheet is for (Save, Import). Given once, a
/// sheet's keys go into the navigation bar on the iPhone (``SheetKeys``) and beside its name on
/// the Mac (``MacSheetChrome``).
struct SheetKey {
    enum Role { case close, cancel, confirm }
    let role: Role
    let label: String
    var disabled = false
    let action: () -> Void
}

/// A sheet's keys in its navigation bar: Close (the system's own close key from iOS 26) or
/// Cancel where a sheet is cancelled, the other at the confirming end.
struct SheetKeys: ToolbarContent {
    let keys: [SheetKey]

    var body: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            if let key = keys.first(where: { $0.role != .confirm }) {
                if key.role == .close {
                    if #available(iOS 26, macOS 26, *) {
                        Button(role: .close, action: key.action)
                            .accessibilityLabel(key.label)
                            .disabled(key.disabled)
                    } else {
                        Button(key.label, action: key.action).disabled(key.disabled)
                    }
                } else {
                    Button(key.label, action: key.action).disabled(key.disabled)
                }
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            if let key = keys.first(where: { $0.role == .confirm }) {
                Button(key.label, action: key.action).disabled(key.disabled)
            }
        }
    }
}

extension View {
    /// A sheet's text field: the system's rounded field on the iPhone, the app's own well on the
    /// Mac (``MacFieldLook``).
    @ViewBuilder
    func sheetField() -> some View {
        #if os(macOS)
        modifier(MacFieldLook())
        #else
        textFieldStyle(.roundedBorder)
        #endif
    }
}

/// A sheet's title and close control. Half height first on the iPhone,
/// a fixed size on the Mac. `path`: the pages pushed inside it (a sheet that walks into folders).
/// `wide`: a sheet whose content can use two columns asks for a page's size where the system
/// gives sheets more than a phone's width (a regular-width window), and for a wider window on
/// the Mac.
struct SheetFrame<Content: View>: View {
    let title: String
    var path: Binding<[String]> = .constant([])
    var wide = false
    @State private var detent = PresentationDetent.medium
    @ViewBuilder let content: Content
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        #if os(macOS)
        MacSheetChrome(
            title: title,
            back: path.wrappedValue.isEmpty ? nil : { path.wrappedValue.removeLast() },
            keys: [SheetKey(role: .close, label: s.t("q.close")) { model.sheet = nil }]
        ) {
            NavigationStack(path: path) {
                content
                    .scrollContentBackground(.hidden)
                    .toolbar(.hidden, for: .windowToolbar)
            }
        }
        .modifier(PageSizing(on: wide))
        .frame(minWidth: 460, idealWidth: wide ? 860 : 520, minHeight: 420, idealHeight: wide ? 680 : 520)
        #else
        NavigationStack(path: path) {
            content
                .scrollContentBackground(.hidden)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if #available(iOS 26, *) {
                            Button(role: .close) { model.sheet = nil }
                        } else {
                            Button(s.t("q.close")) { model.sheet = nil }
                        }
                    }
                }
        }
        .sheetGround()
        .presentationDetents([.medium, .large], selection: $detent)
        .task {
            guard model.sheetScroll != nil else { return }
            try? await Task.sleep(for: .milliseconds(200))
            detent = .large
        }
        .modifier(PageSizing(on: wide))
        #endif
    }
}

/// A page's size for a sheet (iOS 18, macOS 15), where the system makes sheets larger than a form.
private struct PageSizing: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        if on, #available(iOS 18, macOS 15, *) {
            content.presentationSizing(.page)
        } else {
            content
        }
    }
}

/// The outputs to play to (DevicePicker.svelte): the list, read again while the sheet is open,
/// the one picked marked with the signal's dot. On the Mac, network players in a group of their
/// own (looked for while the sheet is open), a network player's volume, and exclusive access;
/// on the iPhone (whose core has no network players), the system's picker under its one output
/// (``RoutePickerRow``) and how that one works. DoP where the output takes it.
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
                    #if os(iOS)
                    RoutePickerRow().modifier(OutputRowGround())
                    #endif
                } header: {
                    // (The list's name, as DevicePicker.svelte's listbox has it.)
                    Text(s.t("dev.list")).font(BrandType.section).foregroundStyle(Palette.on).textCase(nil)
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
                // Bit-perfect mode for the output picked (Android's BitPerfectRow): a switch with
                // what it does there, or why this output can't have it.
                if let current {
                    let offer = bitPerfectOffer(current, platform: model.platform)
                    Section {
                        if offer.possible {
                            Toggle(isOn: Binding(get: { store.bitPerfectMode }, set: { store.setBitPerfectMode($0) })) {
                                option(s.t("bp.title"), s.t(offer.textKey))
                            }
                            .toggleStyle(.switch)
                            .tint(Palette.porcelain)
                            .frame(minHeight: 44)
                            .modifier(OutputRowGround())
                        } else {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(s.t("bp.title")).font(BrandType.bodyLarge).foregroundStyle(Palette.mist)
                                Text(s.t(offer.textKey)).font(BrandType.body).foregroundStyle(Palette.mist)
                            }
                            .accessibilityElement(children: .combine)
                            .modifier(OutputRowGround())
                        }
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
                        .frame(minHeight: 44)
                        .modifier(OutputRowGround())
                    }
                }
                // Left and right, in that order: a tone in each ear, past every processing.
                Section {
                    Button {
                        model.sheet = nil
                        store.channelTest(title: s.t("test.title"), subtitle: s.t("test.subtitle"))
                    } label: {
                        option(s.t("dev.test"), s.t("dev.testHelp"))
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(current == nil)
                    .modifier(OutputRowGround())
                }
            }
            #if os(iOS)
            .listStyle(.plain)
            #endif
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
        .modifier(OutputRowGround())
    }

    private func option(_ title: String, _ help: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(BrandType.bodyLarge).foregroundStyle(Palette.on)
            Text(help).font(BrandType.body).foregroundStyle(Palette.mist)
        }
    }
}

private struct OutputRowGround: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .listRowBackground(Color.clear)
            .listRowSeparatorTint(Look.rule)
        #else
        content
        #endif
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
                #if os(iOS)
                Circle()
                    .fill(picked ? dot : Palette.mistDim.opacity(0.4))
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                #else
                Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(picked ? Palette.on : Palette.mist)
                #endif
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(device.isDefault ? s.t("dev.default", ["name": s.deviceLabel(device.name)]) : s.deviceLabel(device.name))
                            .font(BrandType.bodyLarge)
                            .foregroundStyle(Palette.on)
                        #if os(macOS)
                        if picked { Circle().fill(dot).frame(width: 8, height: 8) }
                        #endif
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
