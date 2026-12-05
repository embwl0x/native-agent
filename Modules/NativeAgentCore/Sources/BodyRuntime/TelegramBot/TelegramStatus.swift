import PersistenceCore
// Blueprint: | `TelegramStatus.swift` | Telegram connection and voice health, with extensible status coding. |

public struct TelegramVoiceTranscriptionStatus: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var backend: String
    public var model: String
    public var maxBytes: Int
    public init(enabled: Bool, backend: String, model: String, maxBytes: Int) {
        self.enabled = enabled
        self.backend = backend
        self.model = model
        self.maxBytes = maxBytes
    }
}

public struct TelegramStatus: Sendable, Codable, Equatable {
    public var enabled: Bool?
    public var tokenConfigured: Bool?
    public var pollerEnabled: Bool?
    public var lastSeenUpdateId: Int?
    public var lastSeenAt: String?
    public var lastReplyAt: String?
    public var lastError: String?
    public var extras: JSONValue?

    public init(
        enabled: Bool? = nil,
        tokenConfigured: Bool? = nil,
        pollerEnabled: Bool? = nil,
        lastSeenUpdateId: Int? = nil,
        lastSeenAt: String? = nil,
        lastReplyAt: String? = nil,
        lastError: String? = nil,
        extras: JSONValue? = nil
    ) {
        self.enabled = enabled
        self.tokenConfigured = tokenConfigured
        self.pollerEnabled = pollerEnabled
        self.lastSeenUpdateId = lastSeenUpdateId
        self.lastSeenAt = lastSeenAt
        self.lastReplyAt = lastReplyAt
        self.lastError = lastError
        self.extras = extras
    }

    private static let knownKeys: Set<String> = [
        "enabled", "tokenConfigured", "pollerEnabled",
        "lastSeenUpdateId", "lastSeenAt", "lastReplyAt", "lastError",
        "extras",
    ]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: JSONKey.self)
        func bool(_ k: String) throws -> Bool? {
            return try c.decodeIfPresent(Bool.self, forKey: JSONKey(k))
        }
        func str(_ k: String) throws -> String? {
            return try c.decodeIfPresent(String.self, forKey: JSONKey(k))
        }
        func int(_ k: String) throws -> Int? {
            return try c.decodeIfPresent(Int.self, forKey: JSONKey(k))
        }
        func jv(_ k: String) throws -> JSONValue? {
            return try c.decodeIfPresent(JSONValue.self, forKey: JSONKey(k))
        }
        self.enabled = try bool("enabled")
        self.tokenConfigured = try bool("tokenConfigured")
        self.pollerEnabled = try bool("pollerEnabled")
        self.lastSeenUpdateId = try int("lastSeenUpdateId")
        self.lastSeenAt = try str("lastSeenAt")
        self.lastReplyAt = try str("lastReplyAt")
        self.lastError = try str("lastError")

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
        try c.encodeIfPresent(enabled, forKey: JSONKey("enabled"))
        try c.encodeIfPresent(tokenConfigured, forKey: JSONKey("tokenConfigured"))
        try c.encodeIfPresent(pollerEnabled, forKey: JSONKey("pollerEnabled"))
        try c.encodeIfPresent(lastSeenUpdateId, forKey: JSONKey("lastSeenUpdateId"))
        try c.encodeIfPresent(lastSeenAt, forKey: JSONKey("lastSeenAt"))
        try c.encodeIfPresent(lastReplyAt, forKey: JSONKey("lastReplyAt"))
        try c.encodeIfPresent(lastError, forKey: JSONKey("lastError"))
        try c.encodeUnknownFields(extras, excluding: Self.knownKeys)
    }
}
