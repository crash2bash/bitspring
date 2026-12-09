import BitSpringModel
import Foundation
import ImageIO
import SwiftUI

/// The library's artwork: asked of the core by album (`cover_path`: the grid's small copy or the
/// whole picture), decoded off the main thread at the size it is shown (an ImageIO thumbnail, so
/// a 4000 px cover never sits in memory whole), and kept in memory up to a limit, the least
/// recently used going first. A tile scrolled away cancels its request before the decoding.
public final class CoverCache: @unchecked Sendable {
    // (`@unchecked`: NSCache is thread-safe, the sets are under their lock, the api is Sendable.)
    private let images = NSCache<NSString, Picture>()
    /// Albums the core has no artwork for (asked once per launch).
    private let missing = NSLock()
    private var none: Set<String> = []
    private let api: PlayerApi
    /// The network's pictures being fetched or fetched (their bytes, for the session: a size not
    /// yet decoded is made from them without asking the server again).
    private let netLock = NSLock()
    private var netFetches: [String: Task<NetArt, Never>] = [:]

    /// What the core answered for a network picture.
    private enum NetArt: Sendable {
        case picture(Data)
        case none
        case failed
    }

    /// A decoded image, as NSCache keeps objects.
    final class Picture: @unchecked Sendable {
        let image: CGImage

        init(_ image: CGImage) {
            self.image = image
        }
    }

    init(api: PlayerApi) {
        self.api = api
        // Decoded pixels: a phone's grid of 540 px tiles is about a megabyte each.
        #if os(macOS)
        images.totalCostLimit = 160 << 20
        #else
        images.totalCostLimit = 64 << 20
        #endif
    }

    /// The size an image is decoded at, for `points` on a screen of `scale`: in steps, so a
    /// window resized a little reuses what it has.
    static func pixels(_ points: CGFloat, scale: CGFloat) -> Int {
        let px = Int((points * scale).rounded(.up))
        return max(64, (px + 63) / 64 * 64)
    }

    private func key(_ id: String, _ pixels: Int) -> NSString { "\(id)/\(pixels)" as NSString }

    /// What is in memory already: drawn at once, with no wait.
    func cached(_ id: String, pixels: Int) -> CGImage? {
        images.object(forKey: key(id, pixels))?.image
    }

    func hasNone(_ id: String) -> Bool {
        missing.withLock { none.contains(id) }
    }

    /// The album's artwork at `pixels` a side (`small`: from the grid's copy), or nil: none, or
    /// the caller went away meanwhile.
    @concurrent
    func load(_ id: String, small: Bool, pixels: Int) async -> CGImage? {
        if let done = cached(id, pixels: pixels) { return done }
        guard !hasNone(id) else { return nil }
        let path: String?
        do {
            path = try await api.coverPath(id, small: small)
        } catch {
            return nil
        }
        guard let path else {
            missing.withLock { _ = none.insert(id) }
            return nil
        }
        // Scrolled away while the core looked: no decoding for nobody.
        guard !Task.isCancelled else { return nil }
        guard let image = Self.decode(path, pixels: pixels) else { return nil }
        return keep(image, id: id, pixels: pixels)
    }

    /// Service covers share the library's decoded-image cache. Failed downloads can be retried.
    @concurrent
    func loadRemote(_ url: URL, pixels: Int, allowDemoFile: Bool = false) async -> CGImage? {
        let id = Self.remoteKey(url)
        if let done = cached(id, pixels: pixels) { return done }
        let image: CGImage?
        if allowDemoFile, url.isFileURL {
            image = Self.decode(url.path, pixels: pixels)
        } else {
            guard url.scheme?.lowercased() == "https",
                  let (file, response) = try? await URLSession.shared.download(from: url),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  !Task.isCancelled
            else { return nil }
            image = Self.decode(file.path, pixels: pixels)
        }
        guard !Task.isCancelled, let image else { return nil }
        return keep(image, id: id, pixels: pixels)
    }

    static func remoteKey(_ url: URL) -> String { "stream-cover:" + url.absoluteString }

    /// A picture a network entry named (a media server's album art, a share's cover.jpg), at
    /// `pixels` a side: asked of the core (`network_art`) once at a time, however many rows
    /// share it (a folder's tracks share its cover); only the thumbnails are kept after, not
    /// the picture's bytes (a big collection would hold hundreds of MB of them). A picture the
    /// core hasn't got is not asked for again. Nil: none, or the row went away.
    @concurrent
    func loadNetwork(_ art: String, pixels: Int) async -> CGImage? {
        let id = Self.networkKey(art)
        if let done = cached(id, pixels: pixels) { return done }
        guard !hasNone(id) else { return nil }
        let fetch = netLock.withLock { () -> Task<NetArt, Never> in
            if let running = netFetches[art] { return running }
            let api = api
            let task = Task<NetArt, Never> {
                do {
                    guard let url = try await api.networkArt(art), let bytes = Self.dataURLBytes(url) else { return .none }
                    return .picture(bytes)
                } catch {
                    return .failed
                }
            }
            netFetches[art] = task
            return task
        }
        let data: Data
        let result = await fetch.value
        // Done: the next row to want it at another size asks again (bytes aren't kept).
        netLock.withLock { _ = netFetches.removeValue(forKey: art) }
        switch result {
        case .picture(let bytes):
            data = bytes
        case .none:
            missing.withLock { _ = none.insert(id) }
            return nil
        case .failed:
            // (Asked again when the row comes back.)
            return nil
        }
        guard !Task.isCancelled, let image = Self.decode(data, pixels: pixels) else { return nil }
        return keep(image, id: id, pixels: pixels)
    }

    static func networkKey(_ art: String) -> String { "net-art:" + art }

    /// The bytes of a `data:…;base64,` URL.
    static func dataURLBytes(_ url: String) -> Data? {
        guard url.hasPrefix("data:"), let comma = url.firstIndex(of: ","), url[..<comma].hasSuffix(";base64") else { return nil }
        return Data(base64Encoded: String(url[url.index(after: comma)...]))
    }

    /// The picture in `data` at most `pixels` a side.
    static func decode(_ data: Data, pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private func keep(_ image: CGImage, id: String, pixels: Int) -> CGImage {
        images.setObject(Picture(image), forKey: key(id, pixels), cost: image.bytesPerRow * image.height)
        return image
    }

    /// The picture in `path` at most `pixels` a side, decoded now.
    static func decode(_ path: String, pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(URL(filePath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// An album's artwork in a square of `side` points: the picture once it is in, until then (and
/// for an album without one) the album's first letter on a ribbed slate square, as the web UI
/// draws it.
struct AlbumCover: View {
    let album: Album
    let side: CGFloat
    /// The grid's small copy (tiles), or the whole picture (the album's page).
    var small = true
    var corner: CGFloat = 14
    /// What VoiceOver calls it ("Cover of …", the web UI's alt text) where it stands on its own
    /// (the album's page); elsewhere it is the row's or the tile's picture, not read.
    var label: String?
    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var scale
    @State private var loaded: CGImage?
    @State private var loadedKey = ""

    var body: some View {
        let px = CoverCache.pixels(side, scale: scale)
        let key = "\(album.id)/\(px)"
        // From memory at once when it is there (no blank frame when a tile scrolls back).
        let image = model.covers.cached(album.id, pixels: px) ?? (loadedKey == key ? loaded : nil)
        ZStack {
            Rectangle().fill(Palette.raised)
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                Ribs()
                Text(String(album.title.prefix(1)))
                    .font(.custom("BarlowSemiCondensed-SemiBold", size: max(18, side * 0.3)))
                    .foregroundStyle(Palette.mistDim)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label ?? "")
        .accessibilityAddTraits(.isImage)
        .accessibilityHidden(label == nil)
        .task(id: album.hasCover ? key : "") {
            guard album.hasCover, image == nil else { return }
            let got = await model.covers.load(album.id, small: small, pixels: px)
            guard !Task.isCancelled, let got else { return }
            withAnimation(Motion.fade) {
                loaded = got
                loadedKey = key
            }
        }
    }
}

/// The web UI's ribbed placeholder: faint vertical lines every 8 points.
private struct Ribs: View {
    var body: some View {
        Canvas { context, size in
            var x: CGFloat = 0
            while x < size.width {
                context.fill(Path(CGRect(x: x, y: 0, width: 2, height: size.height)), with: .color(Palette.porcelain.opacity(0.05)))
                x += 8
            }
        }
    }
}
