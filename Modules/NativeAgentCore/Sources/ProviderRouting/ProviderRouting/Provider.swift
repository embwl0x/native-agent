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
        func str(_ keys: String...) throws -> String? {
            var result: String?
            for k in keys {
                if let v = try c.decodeIfPresent(String.self, forKey: JSONKey(k)) {
                    if result == nil { result = v }
                }
            }
            return result
        }
        func bool(_ keys: String...) throws -> Bool? {
            var result: Bool?
            for k in keys {
                if let v = try c.decodeIfPresent(Bool.self, forKey: JSONKey(k)) {
                    if result == nil { result = v }
                }
            }
            return result
        }
        func jv(_ keys: String...) throws -> JSONValue? {
            for k in keys {
                if let v = try c.decodeIfPresent(JSONValue.self, forKey: JSONKey(k)) {
                    return v
                }
            }
            return nil
        }

        let idVal = try c.decode(String.self, forKey: JSONKey("id"))
        self.id = idVal
        self.displayName = try str("displayName")
        self.configured = try bool("configured")
        self.active = try bool("active")
        self.modelCatalog = try jv("modelCatalog")
        self.oauthStatus = try jv("oauthStatus")
        self.lastError = try str("lastError")
        _ = try str("kind", "surface", "lastTestedAt")

        var unknown = c.unknownFields(excluding: Self.knownKeys)
        if let explicit = try jv("extras"), case .object(let obj) = explicit {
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
