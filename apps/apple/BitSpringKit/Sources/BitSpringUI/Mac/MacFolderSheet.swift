#if os(macOS)
import BitSpringModel
import SwiftUI

/// Library folders on the Mac (``FoldersSheet``'s list there): the folders as rows parted by
/// hairlines under their heading, then Add folder (the porcelain key) and Rescan, a scan's
/// progress and what went wrong. A scroll view of the app's own, not the system's list, whose
/// section bars and row grounds stood out in the sheet.
struct MacLibraryFolders: View {
    let status: LibraryStatus
    let held: [String: LibrarySubfolder]
    @Binding var trail: [String]
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let library = model.library
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PopHeading(s.t("lib.foldersTitle"))
                    .padding(.bottom, 4)
                ForEach(status.folders, id: \.self) { path in
                    LibraryFolderRow(path: path, status: status, held: held[path], skipInside: { trail = [path] })
                        .padding(.vertical, 8)
                    MacHairline()
                }
                if status.folders.isEmpty {
                    PopHint(s.t("lib.noFolders"))
                        .padding(.vertical, 10)
                }
                HStack(spacing: 10) {
                    MacPrimaryKey(label: s.t("lib.addFolder")) { model.chooseLibraryFolder() }
                    GlassKey(height: 32, action: { Task { await library.rescan() } }) {
                        Label(s.t("common.rescan"), systemImage: "arrow.clockwise")
                            .font(Web.font(.medium, 13))
                            .foregroundStyle(Web.porcelain)
                    }
                    .disabled(status.progress != nil)
                }
                .padding(.top, 18)
                if let p = status.progress {
                    VStack(alignment: .leading, spacing: 6) {
                        PopHint(s.t("lib.scanning", ["done": s.num(p.done), "total": s.num(p.total)]))
                        ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
                            .tint(Web.porcelain)
                    }
                    .padding(.top, 14)
                }
                if let error = library.error {
                    PopHint(s.errorText(error), color: Web.alarm)
                        .padding(.top, 12)
                }
                if status.failed > 0 {
                    PopHint(s.tn("lib.failed", Double(status.failed)))
                        .padding(.top, 8)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toolbar(.hidden, for: .windowToolbar)
    }
}

/// "Skip a folder…" on the Mac: the folder's name, what skipping does, then the folders holding
/// tracks inside it, each walked into with a click (where it has folders of its own) or skipped
/// with everything in it.
struct MacSkipList: View {
    let path: String
    @Binding var trail: [String]
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var choices: [LibrarySubfolder]?

    var body: some View {
        let library = model.library
        ScrollView {
            // The rows made as they come into sight (a music folder may hold thousands).
            LazyVStack(alignment: .leading, spacing: 0) {
                PopHeading(FolderPlace.name(path))
                PopHint(s.t("lib.skipHelp"))
                    .padding(.top, 4)
                    .padding(.bottom, 8)
                if let choices {
                    if choices.isEmpty {
                        PopHint(s.t("lib.skipNone"))
                            .padding(.vertical, 10)
                    }
                    ForEach(choices) { folder in
                        HStack(spacing: 12) {
                            Button {
                                trail.append(folder.path)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "folder")
                                        .foregroundStyle(Web.mist)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(folder.name)
                                            .font(Web.font(.medium, 14))
                                            .foregroundStyle(Web.porcelain)
                                        Text(s.tn("lib.nTracks", Double(folder.tracks)))
                                            .font(Web.font(.regular, 12.5))
                                            .foregroundStyle(Web.mist)
                                    }
                                    Spacer(minLength: 0)
                                    if folder.hasSubfolders {
                                        Image(systemName: "chevron.forward")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(Web.mockMistDim)
                                    }
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!folder.hasSubfolders)
                            .accessibilityLabel(folder.hasSubfolders ? s.t("lib.openFolder", ["name": folder.name]) : folder.name)
                            GlassKey(height: 30, padding: 12, action: {
                                Task {
                                    await library.skipFolder(folder.path)
                                    trail = []
                                }
                            }) {
                                Text(s.t("lib.skip")).font(Web.font(.medium, 13)).foregroundStyle(Web.porcelain)
                            }
                            .accessibilityLabel(s.t("lib.skipThis", ["path": folder.name]))
                        }
                        .padding(.vertical, 4)
                        MacHairline()
                    }
                } else {
                    ProgressView().controlSize(.small).padding(.vertical, 12)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toolbar(.hidden, for: .windowToolbar)
        .task { choices = await library.subfolders(path) }
    }
}

/// A hairline between rows (white at 8 %), as the Mac's lists part theirs.
struct MacHairline: View {
    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}
#endif
