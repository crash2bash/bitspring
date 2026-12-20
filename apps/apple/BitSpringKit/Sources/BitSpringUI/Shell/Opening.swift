import BitSpringModel
import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

// Music into the queue, as the web UI's `pickFiles` and its drop handler bring it in.
//
// - Mac: the open panel (files and folders, several at once), files and folders dropped on the
//   window, and files Finder hands the app. The paths go to the core as they are
//   (`expand_paths` walks the folders). The website's build isn't sandboxed; for the Mac App
//   Store's, the access the panel or a drop grants is held while the queue has music from it,
//   and its bookmark is kept with the listening place, so the queue waiting to resume after a
//   quit can still play it (``FileAccess``).
// - iPhone: the system's document picker, any file (the Files app knows no type for DSF and
//   DFF: what isn't audio is left out afterwards, as the web UI does), and files opened in the
//   app from Files or another app. Each is copied while its security-scoped access is held,
//   and the copies are imported into the app's own music folder (`import_files`, which is the
//   library on the iPhone), as the Tauri app did with the picker's temporary copies. The queue
//   then plays files the app owns, with no access to hold or lose.

extension AppModel {
    /// "Add files": the open panel on the Mac, the document picker on the iPhone (for the queue).
    public func openFiles() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = (audioExtensions + archiveExtensions).compactMap { UTType(filenameExtension: $0) }
        panel.prompt = strings.t("common.addFiles")
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            let urls = panel.urls
            MainActor.assumeIsolated { self?.handOver(urls) }
        }
        #else
        importTarget = .queue
        importing = true
        #endif
    }

    /// Files and folders handed to the app (picked, dropped, opened from Finder or Files): into
    /// the queue, which starts playing if nothing plays.
    public func handOver(_ urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        // Music handed over during a blind test: the test ends first (what it interrupted is
        // left for the new music).
        if abx.request != nil {
            let abx = abx
            Task {
                await abx.close(resume: false).value
                handOver(urls)
            }
            return
        }
        #if os(macOS)
        // (Held while the queue has music from it, and across a quit through its bookmark kept
        // with the listening place: see above. Outside a sandbox this grants nothing new.)
        for url in files { store.access.grant(url) }
        store.addPaths(files.map { $0.path(percentEncoded: false) })
        #else
        // Picked with the library's "Add files": into the library only (LibraryFolders.svelte's
        // import); otherwise into the queue too.
        let (store, library) = (store, library)
        let toLibrary = importTarget == .library
        importTarget = .queue
        Task {
            let picked = await Task.detached(priority: .userInitiated) { PickedCopies(files) }.value
            if let failure = picked.failure, picked.paths.isEmpty {
                if toLibrary { library.failedToAdd(failure) } else { store.failedToAdd(failure) }
            } else if toLibrary {
                await library.importFiles(picked.paths)
            } else {
                await store.importFiles(picked.paths).value
            }
            picked.discard()
        }
        #endif
    }
}

#if os(iOS)
/// Copies of files the system handed over, made while their security-scoped access is held,
/// in a folder of their own under the temporary folder. `import_files` moves them into the
/// music folder; what it leaves (a file it had already) goes with ``discard()``.
private struct PickedCopies: Sendable {
    let folder: URL
    var paths: [String] = []
    /// Why the last file that couldn't be copied wasn't.
    var failure: String?

    init(_ urls: [URL]) {
        let fm = FileManager.default
        folder = fm.temporaryDirectory.appending(path: "Picked/\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            failure = error.localizedDescription
            return
        }
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let target = folder.appending(path: url.lastPathComponent)
            // Coordinated: a file in iCloud Drive that isn't on the phone yet is downloaded first.
            var coordinationError: NSError?
            var copyError: (any Error)?
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { readable in
                do {
                    try fm.copyItem(at: readable, to: target)
                } catch {
                    copyError = error
                }
            }
            if let error = copyError ?? coordinationError {
                failure = error.localizedDescription
            } else {
                paths.append(target.path(percentEncoded: false))
            }
        }
    }

    func discard() {
        try? FileManager.default.removeItem(at: folder)
    }
}
#endif

/// Where music comes into the app from outside: the document picker and files opened in the app
/// (iPhone), files and folders dropped on the window (Mac), with a word on the window while
/// they are held over it.
struct FileOpening: ViewModifier {
    @Bindable var model: AppModel
    @State private var dropping = false

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .fileImporter(isPresented: $model.importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { model.handOver(urls) }
            }
            // "Open in BitSpring" from Files or another app.
            .onOpenURL { url in
                model.importTarget = .queue
                model.handOver([url])
            }
        #else
        content
            .dropDestination(for: URL.self) { urls, _ in
                model.handOver(urls)
                return !urls.isEmpty
            } isTargeted: { dropping = $0 }
            .overlay {
                if dropping { DropNote() }
            }
        #endif
    }
}

#if os(macOS)
/// "Release to add to the queue", over the window while files are held over it.
private struct DropNote: View {
    @Environment(\.strings) private var s

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Palette.porcelain.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .background(Palette.ground.opacity(0.55), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            Label(s.t("queue.drop"), systemImage: "plus.circle")
                .font(BrandType.section)
                .foregroundStyle(Palette.on)
        }
        .padding(16)
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}
#endif

/// "Add files", as a button where the queue and the empty player offer it.
struct AddFilesButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        Button { model.openFiles() } label: {
            Label(s.t("common.addFiles"), systemImage: "plus")
                .font(BrandType.labelLarge)
        }
        .help(s.t("common.addFiles"))
    }
}
