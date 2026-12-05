import Foundation
import PersistenceCore
// Blueprint: | `DreamEntry.swift` | Encode durable diary entries and retain unknown fields |

/// Round-trip unknown diary fields through extras while keeping canonical wire keys.
public struct DreamEntry: Sendable, Codable, Equatable, Identifiable {
    public var date: String
    public var filename: String?
    public var content: String?
    public var size: Int?
    public var modifiedAt: String?
    public var extras: JSONValue?

    public var id: String { date }

    public init(
        date: String,
        filename: String? = nil,
        content: String? = nil,
        size: Int? = nil,
        modifiedAt: String? = nil,
        extras: JSONValue? = nil
    ) {
        self.date = date
        self.filename = filename
        self.content = content
        self.size = size
        self.modifiedAt = modifiedAt
        self.extras = extras
    }

    private static let knownKeys: Set<String> = [
        "date", "filename", "content", "size", "modified_at", "extras",
    ]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: JSONKey.self)
        func str(_ k: String) throws -> String? {
            return try c.decodeIfPresent(String.self, forKey: JSONKey(k))
        }
        func intV(_ k: String) throws -> Int? {
            return try c.decodeIfPresent(Int.self, forKey: JSONKey(k))
        }
        func jv(_ k: String) throws -> JSONValue? {
            return try c.decodeIfPresent(JSONValue.self, forKey: JSONKey(k))
        }

        self.date = (try str("date")) ?? ""
        self.filename = try str("filename")
        self.content = try str("content")
        self.size = try intV("size")
        self.modifiedAt = try str("modified_at")

        var unknown = c.unknownFields(excluding: Self.knownKeys)
        if let explicit = try jv("extras") {
            if case .object(let obj) = explicit {
                for (k, v) in obj { unknown[k] = v }
            } else {
                unknown["_extras_value"] = explicit
            }
        }
        self.extras = unknown.isEmpty ? nil : .object(unknown)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: JSONKey.self)
        try c.encode(date, forKey: JSONKey("date"))
        try c.encodeIfPresent(filename, forKey: JSONKey("filename"))
        try c.encodeIfPresent(content, forKey: JSONKey("content"))
        try c.encodeIfPresent(size, forKey: JSONKey("size"))
        try c.encodeIfPresent(modifiedAt, forKey: JSONKey("modified_at"))
        try c.encodeUnknownFields(extras, excluding: Self.knownKeys)
    }
}
