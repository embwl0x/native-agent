import Foundation
import PersistenceCore
// Blueprint: | `Provider.swift` | Saved provider record and checked coding |

public struct Provider: Sendable, Codable, Equatable {
    public var id: String
    public var displayName: String?
    public var configured: Bool?
    public var active: Bool?
    public var modelCatalog: JSONValue?
    public var oauthStatus: JSONValue?
    public var lastError: String?
    public var extras: JSONValue?

    public init(
        id: String,
        displayName: String? = nil,
        configured: Bool? = nil,
        active: Bool? = nil,
        modelCatalog: JSONValue? = nil,
        oauthStatus: JSONValue? = nil,
        lastError: String? = nil,
        extras: JSONValue? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.configured = configured
        self.active = active
        self.modelCatalog = modelCatalog
        self.oauthStatus = oauthStatus
        self.lastError = lastError
        self.extras = extras
    }

    private static let knownKeys: Set<String> = [
        "id",
        "displayName",
        "configured",
        "active",
        "modelCatalog",
        "oauthStatus",
        "lastError",
        "extras",
    ]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: JSONKey.self)
        id = try c.decode(String.self, forKey: JSONKey("id"))
        displayName = try c.decodeIfPresent(String.self, forKey: JSONKey("displayName"))
        configured = try c.decodeIfPresent(Bool.self, forKey: JSONKey("configured"))
        active = try c.decodeIfPresent(Bool.self, forKey: JSONKey("active"))
        modelCatalog = try c.decodeIfPresent(JSONValue.self, forKey: JSONKey("modelCatalog"))
        oauthStatus = try c.decodeIfPresent(JSONValue.self, forKey: JSONKey("oauthStatus"))
        lastError = try c.decodeIfPresent(String.self, forKey: JSONKey("lastError"))
        for key in ["kind", "surface", "lastTestedAt"] {
            _ = try c.decodeIfPresent(String.self, forKey: JSONKey(key))
        }
        var unknown = c.unknownFields(excluding: Self.knownKeys)
        if case .object(let obj)? = try c.decodeIfPresent(JSONValue.self, forKey: JSONKey("extras")) {
            for (k, v) in obj { unknown[k] = v }
        }
        self.extras = unknown.isEmpty ? nil : .object(unknown)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: JSONKey.self)
        try c.encode(id, forKey: JSONKey("id"))
        try c.encodeIfPresent(displayName, forKey: JSONKey("displayName"))
        try c.encodeIfPresent(configured, forKey: JSONKey("configured"))
        try c.encodeIfPresent(active, forKey: JSONKey("active"))
        try c.encodeIfPresent(modelCatalog, forKey: JSONKey("modelCatalog"))
        try c.encodeIfPresent(oauthStatus, forKey: JSONKey("oauthStatus"))
        try c.encodeIfPresent(lastError, forKey: JSONKey("lastError"))
        try c.encodeUnknownFields(extras, excluding: Self.knownKeys)
    }
}
