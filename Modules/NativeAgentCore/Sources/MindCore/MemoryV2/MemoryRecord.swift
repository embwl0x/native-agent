import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `MemoryRecord.swift` | Durable memory record and lossless unknown-field codec |

public struct MemoryRecord: Sendable, Codable, Equatable, Identifiable {
    public var id: String
    public var text: String
    public var layer: String?
    public var memoryKind: String?
    public var personaId: String?
    public var lifecycle: String?
    public var createdAt: String
    public var updatedAt: String?
    public var sourceRunId: String?
    public var status: String?
    public var pinned: Bool?
    public var confidence: Double?
    public var importance: Double?
    public var tags: [String]?
    public var correction: JSONValue?
    public var provenance: JSONValue?
    public var validFrom: String?
    public var validTo: String?
    public var observedAt: String?
    public var evidence: JSONValue?
    public var extras: JSONValue?

    public init(
        id: String,
        text: String,
        layer: String? = nil,
        memoryKind: String? = nil,
        personaId: String? = nil,
        lifecycle: String? = nil,
        createdAt: String,
        updatedAt: String? = nil,
        sourceRunId: String? = nil,
        status: String? = nil,
        pinned: Bool? = nil,
        confidence: Double? = nil,
        importance: Double? = nil,
        tags: [String]? = nil,
        correction: JSONValue? = nil,
        provenance: JSONValue? = nil,
        validFrom: String? = nil,
        validTo: String? = nil,
        observedAt: String? = nil,
        evidence: JSONValue? = nil,
        extras: JSONValue? = nil
    ) {
        self.id = id
        self.text = text
        self.layer = layer
        self.memoryKind = memoryKind
        self.personaId = personaId
        self.lifecycle = lifecycle
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.sourceRunId = sourceRunId
        self.status = status
        self.pinned = pinned
        self.confidence = confidence
        self.importance = importance
        self.tags = tags
        self.correction = correction
        self.provenance = provenance
        self.validFrom = validFrom
        self.validTo = validTo
        self.observedAt = observedAt
        self.evidence = evidence
        self.extras = extras
    }

    private static let knownKeys: Set<String> = [
        "id", "text", "layer", "memoryKind", "personaId", "lifecycle", "createdAt", "updatedAt",
        "sourceRunId", "status", "pinned", "confidence", "importance", "tags",
        "correction",
        "provenance", "validFrom", "validTo", "observedAt", "evidence", "extras",
    ]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: JSONKey.self)
        func str(_ k: String) throws -> String? {
            return try c.decodeIfPresent(String.self, forKey: JSONKey(k))
        }
        func dbl(_ k: String) throws -> Double? {
            return try c.decodeIfPresent(Double.self, forKey: JSONKey(k))
        }
        func boolV(_ k: String) throws -> Bool? {
            return try c.decodeIfPresent(Bool.self, forKey: JSONKey(k))
        }
        func arr(_ k: String) throws -> [String]? {
            return try c.decodeIfPresent([String].self, forKey: JSONKey(k))
        }
        func jv(_ k: String) throws -> JSONValue? {
            return try c.decodeIfPresent(JSONValue.self, forKey: JSONKey(k))
        }

        self.id = (try str("id")) ?? ""
        self.text = (try str("text")) ?? ""
        self.layer = try str("layer")
        self.memoryKind = try str("memoryKind")
        self.personaId = try str("personaId")
        self.lifecycle = try str("lifecycle")
        self.createdAt = (try str("createdAt")) ?? ""
        self.updatedAt = try str("updatedAt")
        self.sourceRunId = try str("sourceRunId")
        self.status = try str("status")
        self.pinned = try boolV("pinned")
        self.confidence = try dbl("confidence")
        self.importance = try dbl("importance")
        self.tags = try arr("tags")
        self.correction = try jv("correction")
        self.provenance = try jv("provenance")
        self.validFrom = try str("validFrom")
        self.validTo = try str("validTo")
        self.observedAt = try str("observedAt")
        self.evidence = try jv("evidence")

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
        try c.encode(id, forKey: JSONKey("id"))
        try c.encode(text, forKey: JSONKey("text"))
        try c.encodeIfPresent(layer, forKey: JSONKey("layer"))
        try c.encodeIfPresent(memoryKind, forKey: JSONKey("memoryKind"))
        try c.encodeIfPresent(personaId, forKey: JSONKey("personaId"))
        try c.encodeIfPresent(lifecycle, forKey: JSONKey("lifecycle"))
        try c.encode(createdAt, forKey: JSONKey("createdAt"))
        try c.encodeIfPresent(updatedAt, forKey: JSONKey("updatedAt"))
        try c.encodeIfPresent(sourceRunId, forKey: JSONKey("sourceRunId"))
        try c.encodeIfPresent(status, forKey: JSONKey("status"))
        try c.encodeIfPresent(pinned, forKey: JSONKey("pinned"))
        try c.encodeIfPresent(confidence, forKey: JSONKey("confidence"))
        try c.encodeIfPresent(importance, forKey: JSONKey("importance"))
        try c.encodeIfPresent(tags, forKey: JSONKey("tags"))
        try c.encodeIfPresent(correction, forKey: JSONKey("correction"))
        try c.encodeIfPresent(provenance, forKey: JSONKey("provenance"))
        try c.encodeIfPresent(validFrom, forKey: JSONKey("validFrom"))
        try c.encodeIfPresent(validTo, forKey: JSONKey("validTo"))
        try c.encodeIfPresent(observedAt, forKey: JSONKey("observedAt"))
        try c.encodeIfPresent(evidence, forKey: JSONKey("evidence"))
        try c.encodeUnknownFields(extras, excluding: Self.knownKeys)
        if case .object(let fields)? = extras {
            let collisions = fields.filter { Self.knownKeys.contains($0.key) }
            if !collisions.isEmpty {
                try c.encode(JSONValue.object(collisions), forKey: JSONKey("extras"))
            }
        }
    }
}
