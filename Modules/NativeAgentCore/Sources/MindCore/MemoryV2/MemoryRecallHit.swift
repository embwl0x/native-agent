import Foundation
import PersistenceCore
// Blueprint: | `MemoryRecallHit.swift` | Recall result with score, preview and retained fields |

public struct MemoryRecallHit: Sendable, Codable, Equatable {
    public var score: Double
    public var sessionId: String?
    public var role: String?
    public var ts: String?
    public var preview: String
    public var content: String?
    public var source: String?
    public var extras: JSONValue?

    public init(
        score: Double,
        sessionId: String? = nil,
        role: String? = nil,
        ts: String? = nil,
        preview: String,
        content: String? = nil,
        source: String? = nil,
        extras: JSONValue? = nil
    ) {
        self.score = score
        self.sessionId = sessionId
        self.role = role
        self.ts = ts
        self.preview = preview
        self.content = content
        self.source = source
        self.extras = extras
    }

    enum CodingKeys: String, CodingKey {
        case score
        case sessionId = "session_id"
        case role
        case ts
        case preview
        case content
        case source
        case extras
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.score = try c.decodeIfPresent(Double.self, forKey: .score) ?? 0
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId)
        self.role = try c.decodeIfPresent(String.self, forKey: .role)
        self.ts = try c.decodeIfPresent(String.self, forKey: .ts)
        self.preview = try c.decodeIfPresent(String.self, forKey: .preview) ?? ""
        self.content = try c.decodeIfPresent(String.self, forKey: .content)
        self.source = try c.decodeIfPresent(String.self, forKey: .source)
        self.extras = try c.decodeIfPresent(JSONValue.self, forKey: .extras)
    }
}
