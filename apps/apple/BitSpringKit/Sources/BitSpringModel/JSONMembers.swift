import Foundation

/// Some members of a JSON object, each as the very text it has there, read as a stream: the
/// others are passed over and never held (a library index's tracks, megabytes of them, when only
/// its folder lists are wanted). The text comes back unchanged, numbers and all: what is taken
/// from one file and written into another stays as its reader wrote it.
///
/// It finds members; it doesn't check the JSON between them (what is taken is decoded by whoever
/// takes it). A document that ends before its object does, or isn't an object, is refused.
enum JSONMembers {
    struct Unreadable: Error, CustomStringConvertible {
        let description: String
    }

    /// The members `keys` of the object in `data`, by key (one it doesn't have is left out).
    static func read(_ keys: Set<String>, from data: Data) throws -> [String: Data] {
        var scan = Scan(keys: keys)
        for byte in data where !scan.done { try scan.take(byte) }
        return try scan.finish()
    }

    /// The same of the object in `file`, read a piece at a time.
    static func read(_ keys: Set<String>, from file: URL) throws -> [String: Data] {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var scan = Scan(keys: keys)
        while !scan.done, let chunk = try handle.read(upToCount: 1 << 16), !chunk.isEmpty {
            for byte in chunk where !scan.done { try scan.take(byte) }
        }
        return try scan.finish()
    }

    /// The scanner's state, one byte at a time.
    private struct Scan {
        enum Phase { case key, colon, value }

        let keys: Set<String>
        var found: [String: Data] = [:]
        var depth = 0
        var phase = Phase.key
        var inString = false
        var escaped = false
        /// The top-level key being read, and the last one read.
        var keyBytes: [UInt8]?
        var key = ""
        /// The value at the top level has begun (its first byte seen).
        var valueBegun = false
        /// The value being kept, while it is one of `keys`.
        var kept: Data?
        var done = false

        init(keys: Set<String>) {
            self.keys = keys
        }

        mutating func take(_ b: UInt8) throws {
            if inString {
                kept?.append(b)
                if escaped {
                    escaped = false
                    keyBytes?.append(b)
                } else if b == UInt8(ascii: "\\") {
                    escaped = true
                    keyBytes?.append(b)
                } else if b == UInt8(ascii: "\"") {
                    inString = false
                    if let k = keyBytes {
                        key = String(decoding: k, as: UTF8.self)
                        keyBytes = nil
                        phase = .colon
                    }
                } else {
                    keyBytes?.append(b)
                }
                return
            }
            let space = b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
            if depth == 0 {
                if space { return }
                guard b == UInt8(ascii: "{") else { throw Unreadable(description: "not a JSON object") }
                depth = 1
                phase = .key
                return
            }
            if depth == 1 && phase == .value && !valueBegun && !space && b != UInt8(ascii: ",") && b != UInt8(ascii: "}") {
                valueBegun = true
                if keys.contains(key) { kept = Data() }
            }
            switch b {
            case UInt8(ascii: "\""):
                inString = true
                if depth == 1 && phase == .key {
                    keyBytes = []
                } else {
                    kept?.append(b)
                }
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
                kept?.append(b)
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                if depth == 0 {
                    endValue()
                    done = true
                } else {
                    kept?.append(b)
                }
            case UInt8(ascii: ","):
                if depth == 1 {
                    endValue()
                    phase = .key
                } else {
                    kept?.append(b)
                }
            case UInt8(ascii: ":"):
                if depth == 1 && phase == .colon {
                    phase = .value
                    valueBegun = false
                } else {
                    kept?.append(b)
                }
            default:
                kept?.append(b)
            }
        }

        private mutating func endValue() {
            if let kept { found[key] = kept }
            kept = nil
            valueBegun = false
        }

        func finish() throws -> [String: Data] {
            guard done else { throw Unreadable(description: "the JSON ends before its object does") }
            return found
        }
    }
}
