import BitSpringModel
import SwiftUI

/// The headphone profiles (HeadphonePicker.svelte): the built-in ones at once, AutoEQ's whole
/// catalogue as soon as the core has it (it downloads it once a month and keeps it), searched by
/// every word typed off the main actor, the first matches listed lazily; a model measured by
/// several people asks whose measurement. The profile picked becomes a preset playing on the
/// output picked. Opened from the headphone hint, it starts with the model typed in.
struct HeadphonePicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var text: String
    @State private var index: HeadphoneIndex?
    /// The built-in profiles, once asked for (none if they couldn't be read).
    @State private var builtIn: [HeadphoneProfile]?
    @State private var catalog = CatalogLoad.loading
    @State private var matches: [HeadphoneModel] = []
    @State private var total = 0
    @State private var path: [String] = []
    @State private var busy = false
    @State private var error: EngineError?

    private enum CatalogLoad: Equatable {
        case loading, ready, failed(String)
    }

    init(query: String) {
        _text = State(initialValue: query)
    }

    var body: some View {
        NavigationStack(path: $path) {
            list
                .navigationTitle(s.t("eq.hpTitle"))
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(prompt))
                #else
                .searchable(text: $text, prompt: Text(prompt))
                #endif
                .autocorrectionDisabled()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(s.t("eq.cancel")) { model.eq.picking = nil }
                    }
                }
                .navigationDestination(for: String.self) { name in
                    if let m = index?.models.first(where: { $0.name == name }) {
                        Measures(model: m, busy: busy, error: error) { pick(m, $0) }
                    }
                }
        }
        .background(Palette.sheet)
        .presentationBackground(Palette.sheet)
        .preferredColorScheme(.dark)
        .environment(\.layoutDirection, s.locale.rtl ? .rightToLeft : .leftToRight)
        .environment(\.locale, s.systemLocale)
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 560, minHeight: 520, idealHeight: 620)
        #endif
        .task { await load(refresh: false) }
        .task(id: SearchKey(text: text, models: index?.models.count ?? 0)) { await search() }
    }

    private struct SearchKey: Equatable {
        let text: String
        let models: Int
    }

    private var prompt: String {
        catalog == .ready ? s.t("eq.hpSearchAll", ["n": s.num(index?.models.count ?? 0)]) : s.t("eq.hpSearch")
    }

    private var list: some View {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return List {
            Section {
                ForEach(matches) { m in
                    Button { open(m) } label: { row(m, query: q) }
                        .buttonStyle(.plain)
                        .disabled(busy)
                        .listRowBackground(Color.clear)
                }
            } header: {
                status(q)
            }
            // What is found or not, the catalogue's state, the credit: under the list, on the
            // sheet's own ground.
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    if !q.isEmpty && total == 0 && index != nil {
                        Text(s.sentences(s.t("eq.hpNone", ["q": q]), catalog == .ready ? nil : s.t("eq.hpNoneOffline")))
                            .font(BrandType.body)
                            .foregroundStyle(Palette.mist)
                    }
                    if case .failed(let detail) = catalog {
                        Text(s.sentences(s.t("eq.hpOffline"), detail))
                            .font(BrandType.body)
                            .foregroundStyle(Palette.mist)
                        Button(s.t("eq.hpRetry")) { Task { await load(refresh: true) } }
                            .font(BrandType.labelLarge)
                            .tint(Palette.on)
                    }
                    if let error {
                        Text(s.errorText(error))
                            .font(BrandType.label)
                            .foregroundStyle(Palette.alarm)
                    }
                    Text(s.t("eq.hpCredit"))
                        .font(BrandType.small)
                        .foregroundStyle(Palette.mistDim)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 52)
    }

    @ViewBuilder private func status(_ q: String) -> some View {
        HStack(spacing: 8) {
            Group {
                if q.isEmpty {
                    Text(s.t("eq.hpPopular"))
                } else if total > HeadphoneIndex.limit {
                    Text(s.t("eq.hpFirst", ["n": s.num(HeadphoneIndex.limit), "total": s.num(total)]))
                } else if total > 0 {
                    Text(s.tn("eq.hpFound", Double(total)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // (The catalogue on its way: said, as the web UI's line, beside a small spinner.)
            if catalog == .loading {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(s.t("eq.hpLoading"))
                        .foregroundStyle(Palette.mistDim)
                }
            }
        }
        .font(BrandType.small)
        .foregroundStyle(Palette.mist)
        .textCase(nil)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    /// The model's name, the parts typed marked; how many measured it, or who.
    private func row(_ m: HeadphoneModel, query: String) -> some View {
        let name = HeadphoneIndex.pieces(m.name, query: query).reduce(Text("")) { text, piece in
            text + Text(piece.text).foregroundStyle(piece.hit ? Palette.on : Palette.mist).fontWeight(piece.hit ? .semibold : .regular)
        }
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            name
                .font(BrandType.bodyLarge)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(m.measures.count > 1 ? s.tn("eq.hpMeasures", Double(m.measures.count)) : m.measures.first?.source ?? "")
                .font(BrandType.small)
                .foregroundStyle(Palette.mistDim)
            if m.measures.count > 1 {
                Image(systemName: "chevron.forward")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.mistDim)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// The built-in profiles at once, then the catalogue (the core's copy, or downloaded once),
    /// whether the built-in ones came or not; "Try again" asks for the catalogue only.
    private func load(refresh: Bool) async {
        let eq = model.eq
        catalog = .loading
        if builtIn == nil {
            let (profiles, failed) = await eq.builtInProfiles()
            builtIn = profiles
            if let failed { error = failed }
            if index == nil { index = HeadphoneIndex(builtIn: profiles) }
        }
        let built = builtIn ?? []
        do {
            let all = try await eq.catalog(refresh: refresh)
            index = await Task.detached(priority: .userInitiated) { HeadphoneIndex(builtIn: built, catalog: all) }.value
            catalog = .ready
        } catch {
            catalog = .failed(s.errorText(engineError(error)))
        }
    }

    /// The models matching what is typed, worked out off the main actor; the first ones listed.
    private func search() async {
        guard let index else { return }
        let q = text
        let found = await Task.detached(priority: .userInitiated) { index.search(q) }.value
        guard !Task.isCancelled else { return }
        matches = Array(found.prefix(HeadphoneIndex.limit))
        total = found.count
    }

    private func open(_ m: HeadphoneModel) {
        if m.measures.count == 1, let only = m.measures.first {
            pick(m, only)
        } else {
            path = [m.name]
        }
    }

    private func pick(_ m: HeadphoneModel, _ measure: HeadphoneMeasure) {
        guard !busy else { return }
        busy = true
        error = nil
        let eq = model.eq
        Task {
            do {
                try await eq.addProfile(name: m.name, index: measure.index, source: measure.source)
                eq.picking = nil
            } catch {
                self.error = engineError(error)
            }
            busy = false
        }
    }
}

/// A model measured by several people: whose measurement, the most careful first.
private struct Measures: View {
    let model: HeadphoneModel
    let busy: Bool
    let error: EngineError?
    let pick: (HeadphoneMeasure) -> Void
    @Environment(\.strings) private var s

    var body: some View {
        List {
            Section {
                ForEach(Array(model.measures.enumerated()), id: \.offset) { i, m in
                    Button { pick(m) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(m.source)
                                .font(BrandType.bodyLarge)
                                .foregroundStyle(Palette.on)
                            if i == 0 {
                                Text(s.t("eq.hpBest"))
                                    .font(BrandType.smallMedium)
                                    .foregroundStyle(Palette.ink)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Palette.porcelain, in: Capsule())
                            }
                            Spacer(minLength: 8)
                            if let rig = m.rig {
                                Text(rig)
                                    .font(BrandType.small)
                                    .foregroundStyle(Palette.mistDim)
                            }
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                    .listRowBackground(Color.clear)
                    .accessibilityElement(children: .combine)
                }
            } header: {
                Text(s.t("eq.hpWhich"))
                    .font(BrandType.small)
                    .foregroundStyle(Palette.mist)
                    .textCase(nil)
                    .fixedSize(horizontal: false, vertical: true)
            } footer: {
                if let error {
                    Text(s.errorText(error))
                        .font(BrandType.label)
                        .foregroundStyle(Palette.alarm)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Palette.sheet)
        .navigationTitle(model.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
