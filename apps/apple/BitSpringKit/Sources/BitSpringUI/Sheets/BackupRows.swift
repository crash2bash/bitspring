import BitSpringModel
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

/// Settings › Backup (Android's BackupRows.kt): save all the settings to a file the user chooses
/// (the save panel, or the document picker: a backup inside the app's folders would go with the
/// app), and bring them back from one, which replaces the current ones. The Mac starts again
/// to put them in place; the iPhone can't start itself again, so they wait for its next start.
/// What the rows do; the Mac's and the iPhone's rows show it (``MacBackup``, ``BackupSection``).
@MainActor
@Observable
final class SettingsBackupFlow {
    /// What the last save, read or restore said, shown under the rows until the next.
    enum Note: Equatable {
        case saved(String), failed(String), notOne, staged

        func text(_ s: Strings) -> String {
            switch self {
            case .saved(let name): s.t("settings.backupSaved", ["name": name])
            case .failed(let detail): s.t("settings.backupFailed", ["detail": detail])
            case .notOne: s.t("settings.backupNotOne")
            case .staged: s.t("settings.backupStaged")
            }
        }

        var failed: Bool {
            switch self {
            case .failed, .notOne: true
            case .saved, .staged: false
            }
        }
    }

    /// A backup read and waiting for the user's yes: its text and the version that saved it.
    struct Pending: Equatable {
        let text: String
        let version: String
    }

    var note: Note?
    var pending: Pending?
    /// The backup made, for the save panel to write.
    var document: BackupFile?
    var saving = false
    var opening = false
    /// A save or a read under way: the rows wait for it.
    var busy = false

    /// The backup of the settings as they are now, checked as a restore will check it (a backup
    /// that couldn't be restored isn't one); then the save panel.
    func save(_ model: AppModel) {
        guard let dir = model.dataFolder, !busy else { return }
        note = nil
        busy = true
        let version = model.version
        Task {
            defer { busy = false }
            // A setting changed a moment ago is written on a queue of its own: on disk first.
            await model.settings.flush()
            do {
                // (Off the main actor: the playlists and the library can be megabytes of JSON.)
                let (text, back) = try await Task.detached {
                    let text = try SettingsBackup.pack(dataDir: dir, version: version)
                    return (text, SettingsBackup.read(text))
                }.value
                guard let back, await model.store.backupReads(back) else { throw SettingsBackup.Failure("the settings don't read back") }
                document = BackupFile(text: text)
                saving = true
            } catch {
                note = .failed(Self.detail(error))
            }
        }
    }

    /// The save panel wrote it (or couldn't).
    func saved(_ result: Result<URL, any Error>, platform: Platform) {
        switch result {
        case .success(let url):
            // On the Mac where it went; on the iPhone its name (the Files app's places aren't
            // paths anyone reads).
            note = .saved(platform == .mac ? url.path(percentEncoded: false) : url.lastPathComponent)
        case .failure(let error):
            note = .failed(Self.detail(error))
        }
        document = nil
    }

    /// A file picked to restore from: read, and checked by the core's own readers (a playlist it
    /// wouldn't read would leave none), before the question.
    func open(_ url: URL, _ model: AppModel) {
        note = nil
        pending = nil
        busy = true
        Task {
            defer { busy = false }
            // (The picked file is the user's: the sandbox lets it be read while this is held.)
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let (text, backup) = try await Task.detached {
                    let text = try SettingsBackup.readFile(url)
                    return (text, SettingsBackup.read(text))
                }.value
                if let backup, !backup.isEmpty, await model.store.backupReads(backup) {
                    pending = Pending(text: text, version: backup.app.isEmpty ? "?" : backup.app)
                } else {
                    note = .notOne
                }
            } catch {
                note = .failed(Self.detail(error))
            }
        }
    }

    /// The yes: the backup left for the next start to put in place; the Mac starts again now
    /// (`close` puts away the sheet the restore was chosen in, which would keep it from quitting).
    func restore(_ model: AppModel, close: @escaping @MainActor () -> Void) {
        guard let p = pending, let dir = model.dataFolder else { return }
        pending = nil
        Task {
            do {
                try await Task.detached { try SettingsBackup.stage(dataDir: dir, text: p.text) }.value
            } catch {
                note = .failed(Self.detail(error))
                return
            }
            #if os(macOS)
            // Staged: whatever happens to the new start, the next one puts it in place (and the
            // note says so, not that it failed).
            do {
                try await AppRelaunch.now(closing: close)
            } catch {
                note = .staged
            }
            #else
            note = .staged
            #endif
        }
    }

    /// A restore already waits for the next start (the iPhone): said, until something else is.
    func look(_ model: AppModel) {
        guard model.platform == .iPhone, note == nil, let dir = model.dataFolder else { return }
        if FileManager.default.fileExists(atPath: dir.appending(path: SettingsBackup.staged).path) { note = .staged }
    }

    /// "BitSpring settings 2026-12-13", as Android names it.
    static var fileName: String {
        "BitSpring settings \(Date().formatted(.iso8601.year().month().day()))"
    }

    private static func detail(_ error: any Error) -> String {
        if let failure = error as? SettingsBackup.Failure { return failure.description }
        return error.localizedDescription
    }
}

/// A backup's text, for the save panel (or the document picker) to write.
struct BackupFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        text = configuration.file.regularFileContents.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

/// The backup's panels and its question, on whatever shows the rows: the save panel, the open
/// panel (any file: one sent over a messenger or kept in a cloud comes as whatever its provider
/// guesses), and "Replace the current settings…?".
struct BackupPanels: ViewModifier {
    @Bindable var flow: SettingsBackupFlow
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            // (Each panel on a view of its own: two on one view, and only one of them opens.)
            .background {
                Color.clear.fileExporter(isPresented: $flow.saving, document: flow.document, contentType: .json, defaultFilename: SettingsBackupFlow.fileName) { result in
                    flow.saved(result, platform: model.platform)
                }
            }
            .background {
                Color.clear.fileImporter(isPresented: $flow.opening, allowedContentTypes: [.item]) { result in
                    switch result {
                    case .success(let url): flow.open(url, model)
                    case .failure(let error): flow.note = .failed(error.localizedDescription)
                    }
                }
            }
            .onChange(of: flow.saving) { _, now in
                // (Cancelled: the panel closes without a result.)
                if !now { flow.document = nil }
            }
            .alert(s.t("settings.backupRestore"), isPresented: Binding(get: { flow.pending != nil }, set: { if !$0 { flow.pending = nil } })) {
                Button(s.t("settings.backupRestoreNow"), role: .destructive) { flow.restore(model) { dismiss() } }
                Button(s.t("pl.cancel"), role: .cancel) { flow.pending = nil }
            } message: {
                // The Mac starts again; the iPhone takes them at its next start.
                let key = model.platform == .mac ? "settings.backupConfirm" : "settings.backupConfirmLater"
                Text(s.t(key, ["version": flow.pending?.version ?? "?"]))
            }
            .task { flow.look(model) }
    }
}

/// The iPhone's rows, in Settings' form: save (with what a backup holds), restore, and what the
/// last of them said.
struct BackupSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var flow = SettingsBackupFlow()

    var body: some View {
        Section {
            Button { flow.save(model) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(s.t("settings.backupSave")).font(BrandType.bodyLarge).foregroundStyle(Palette.on)
                    Text(s.t("settings.backupSaveHelp")).font(BrandType.body).foregroundStyle(Palette.mist)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                flow.note = nil
                flow.opening = true
            } label: {
                Text(s.t("settings.backupRestore")).font(BrandType.bodyLarge).foregroundStyle(Palette.on)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let note = flow.note {
                Text(note.text(s))
                    .font(BrandType.body)
                    .foregroundStyle(note.failed ? Palette.alarm : Palette.mist)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        } header: {
            Text(s.t("settings.backup")).font(BrandType.section).foregroundStyle(Palette.mist).textCase(nil)
        }
        .disabled(flow.busy)
        .modifier(BackupPanels(flow: flow))
    }
}

#if os(macOS)
/// The Mac starts again: a new copy of the app, told to wait for this one to quit
/// (`-restoreAfter`), puts the staged backup in place before it reads anything (AppStart).
///
/// The launch is not awaited to its end: the new copy finishes starting only once this one has
/// quit, so that would wait out its 20 s. A failure that comes back at once (the app can't be
/// opened) is thrown; otherwise this copy quits after a moment. The sheet the restore was chosen
/// in is closed first (`closing`, SwiftUI's own dismiss: AppKit's endSheet leaves a SwiftUI sheet
/// in place), and its going waited for: AppKit doesn't quit an app while a window has a sheet on it.
@MainActor
enum AppRelaunch {
    static func now(closing close: @MainActor () -> Void) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.arguments = ["-restoreAfter", String(ProcessInfo.processInfo.processIdentifier)]
        let failed = LaunchFailure()
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, error in
            if let error { failed.set(error) }
        }
        try await Task.sleep(for: .seconds(1))
        if let error = failed.get() { throw error }
        close()
        let until = Date().addingTimeInterval(2)
        while NSApp.windows.contains(where: { $0.attachedSheet != nil }), Date() < until {
            try? await Task.sleep(for: .milliseconds(50))
        }
        NSApp.terminate(nil)
    }
}

/// The launch's error, from whatever queue NSWorkspace answers on.
private final class LaunchFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var error: (any Error)?
    func set(_ e: any Error) { lock.withLock { error = e } }
    func get() -> (any Error)? { lock.withLock { error } }
}
#endif
