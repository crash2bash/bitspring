import Foundation

/// An error from the core, as the web UI got it: a `code` (hifi_engine::UserError, the
/// `EngineError` of api.ts) and, for some codes, more fields (`detail`, `device`, `khz`, ...),
/// kept in ``json``. `"other"` is the code of everything without one of its own: an unknown
/// command, arguments that don't fit, a command that broke; its words are in ``message``.
public struct CoreError: Error, Sendable, Hashable, CustomStringConvertible {
    /// The code: `"other"`, `"deviceBusy"`, `"rateRefused"`, ...
    public let code: String
    /// The `message` field: the failing part's own words, for code `"other"`.
    public let message: String?
    /// The whole error as a JSON object, `{"code": ..., ...}`, for the fields some codes carry.
    public let json: Data

    /// Read the error the core gave. A JSON object with a `code` is taken as it is. A few
    /// commands reject with plain text, which comes as a JSON string (`"some text"`): that is
    /// code `"other"` with that message, as api.ts's `errorText` shows it. Anything else (which
    /// the core never sends) is code `"other"` with the text as the message.
    public init(json: Data) {
        if let head = try? JSONDecoder().decode(Head.self, from: json) {
            self.code = head.code
            self.message = head.message
            self.json = json
        } else if let text = try? JSONDecoder().decode(String.self, from: json) {
            self = .other(text)
        } else {
            self = .other(String(decoding: json, as: UTF8.self))
        }
    }

    /// `{"code":"other","message":...}`, for errors of the Swift side itself.
    public static func other(_ message: String) -> CoreError {
        CoreError(code: "other", message: message)
    }

    private init(code: String, message: String) {
        self.code = code
        self.message = message
        // (Encoding two strings can't fail.)
        self.json = (try? JSONEncoder().encode(Head(code: code, message: message))) ?? Data()
    }

    /// The error read as `T`: a type with the fields of its code.
    public func decode<T: Decodable>(as type: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(T.self, from: json)
    }

    /// One field of the error (`detail`, `device`, `khz`, ...), if it has it as a `T`.
    public func field<T: Decodable>(_ name: String, as type: T.Type = T.self) -> T? {
        let decoder = JSONDecoder()
        decoder.userInfo[Field<T>.name] = name
        return (try? decoder.decode(Field<T>.self, from: json))?.value
    }

    public var description: String {
        message.map { "\(code): \($0)" } ?? code
    }

    private struct Head: Codable {
        let code: String
        let message: String?
    }

    /// Reads the one key named in the decoder's `userInfo`.
    private struct Field<T: Decodable>: Decodable {
        static var name: CodingUserInfoKey { CodingUserInfoKey(rawValue: "field")! }
        let value: T?

        init(from decoder: any Decoder) throws {
            let key = AnyKey(stringValue: decoder.userInfo[Self.name] as? String ?? "")
            value = try? decoder.container(keyedBy: AnyKey.self).decodeIfPresent(T.self, forKey: key)
        }
    }

    private struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

extension CoreError: LocalizedError {
    /// The message for code `"other"`; otherwise the code (the screens word codes themselves,
    /// in the UI's language, as api.ts's `errorText` does).
    public var errorDescription: String? { message ?? code }
}
