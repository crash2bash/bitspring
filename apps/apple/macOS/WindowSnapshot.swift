#if DEBUG
import AppKit

/// `-snapshot <prefix>` (debug builds): every few seconds, each window of the app (a sheet is a
/// window of its own) drawn by the app itself into `<prefix>.<n>.png`. For looking at the Mac's
/// screens where the window server can't capture them (a display asleep, a remote session): the
/// views draw in the app all the same. (Glass and materials, which the window server composes,
/// come out flat.)
@MainActor
enum WindowSnapshot {
    static func start(to prefix: String) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            while true {
                write(to: prefix)
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private static func write(to prefix: String) {
        for (i, window) in NSApp.windows.filter(\.isVisible).enumerated() {
            // (The frame view holds the title bar and the toolbar too.)
            guard let view = window.contentView?.superview ?? window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: "\(prefix).\(i).png"))
            // What draws in layers of its own (a scroll view's content) comes from the layers.
            let scale = window.backingScaleFactor
            if let layer = view.layer,
               let context = CGContext(data: nil, width: Int(view.bounds.width * scale), height: Int(view.bounds.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                context.scaleBy(x: scale, y: scale)
                layer.render(in: context)
                if let image = context.makeImage() {
                    try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(filePath: "\(prefix).\(i).layers.png"))
                }
            }
        }
    }
}
#endif
