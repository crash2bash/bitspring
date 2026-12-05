import CoreImage
import Foundation

/// The phone remote's QR code as the core makes it (remote.rs's `qr_svg`, the `qrcode` crate's
/// SVG): a square of `size` units, light, with dark rectangles on it. Read from that markup so
/// the screens can draw it with their own means (SwiftUI has no SVG view): the crate writes one
/// `<path>` of rectangles, each `M{x} {y}h{w}v{h}H{x}V{y}`.
public struct QrCode: Sendable, Hashable {
    public struct Module: Sendable, Hashable {
        public var x: Int
        public var y: Int
        public var width: Int
        public var height: Int
    }

    /// The side of the square (the viewBox), in the units the modules are given in.
    public var size: Int
    public var dark: [Module]

    public init(size: Int, dark: [Module]) {
        self.size = size
        self.dark = dark
    }

    /// The code in `svg`, or nil when it isn't the crate's markup.
    public init?(svg: String) {
        guard let box = Self.attribute("viewBox", in: svg) else { return nil }
        let numbers = box.split(separator: " ").compactMap { Int($0) }
        guard numbers.count == 4, numbers[2] > 0, numbers[2] == numbers[3] else { return nil }
        guard let d = Self.attribute("d", in: svg) else { return nil }
        var modules: [Module] = []
        // "M4 4h1v1H4V4M5 4h1v1H5V4": each M opens one rectangle.
        for part in d.split(separator: "M") {
            var scanner = Substring(part)
            guard let x = Self.number(&scanner), scanner.popFirst() == " ", let y = Self.number(&scanner),
                  scanner.popFirst() == "h", let w = Self.number(&scanner),
                  scanner.popFirst() == "v", let h = Self.number(&scanner)
            else { return nil }
            modules.append(Module(x: x, y: y, width: w, height: h))
        }
        size = numbers[2]
        dark = modules
    }

    private static func attribute(_ name: String, in svg: String) -> String? {
        guard let start = svg.range(of: " \(name)=\"") else { return nil }
        let rest = svg[start.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }

    private static func number(_ s: inout Substring) -> Int? {
        let digits = s.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, let n = Int(digits) else { return nil }
        s = s.dropFirst(digits.count)
        return n
    }

    /// `text` as such a code, in the crate's markup: what the stand-in core shows for its
    /// remote. Made by Core Image, each module 8 units, a quiet zone of four modules.
    public static func svg(for text: String) -> String? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let image = filter.outputImage else { return nil }
        // (Core Image adds a quiet zone of one module; the crate's is four.)
        let extent = image.extent.integral
        let side = Int(extent.width)
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        context.render(image, toBitmap: &pixels, rowBytes: side * 4, bounds: extent, format: .RGBA8, colorSpace: nil)
        let unit = 8
        let quiet = 3
        let total = (side + 2 * quiet) * unit
        var d = ""
        for row in 0..<side {
            for col in 0..<side where pixels[(row * side + col) * 4] < 128 {
                let x = (col + quiet) * unit
                let y = (row + quiet) * unit
                d += "M\(x) \(y)h\(unit)v\(unit)H\(x)V\(y)"
            }
        }
        return ##"<?xml version="1.0" standalone="yes"?><svg xmlns="http://www.w3.org/2000/svg" version="1.1" width="\##(total)" height="\##(total)" viewBox="0 0 \##(total) \##(total)" shape-rendering="crispEdges"><rect x="0" y="0" width="\##(total)" height="\##(total)" fill="#fff"/><path fill="#000" d="\##(d)"/></svg>"##
    }
}
