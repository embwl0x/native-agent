import Foundation
import CryptoKit
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SenseRecord.swift` | Installed sense records, lifecycle, origin and reach |

public enum SenseStatus: String, Codable, Sendable { case draft, on, off, unavailable }

public enum SenseLanguage: String, Codable, Sendable { case javascript, native }

public enum SenseMode: String, Codable, Sendable { case onCall = "on_call", live }

public enum SenseOrigin: String, Codable, Sendable {
    case builtIn = "built in", grown, shared

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        guard let origin = Self(rawValue: value) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown sense origin: \(value)"))
        }
        self = origin
    }
}

/// Sandbox declarations must never expose secrets, credentials, Trust, approvals or persona.
public struct SenseReach: Codable, Sendable, Hashable {
    /// Ordinary source files arrive through the provider; declared paths grant only additional read-only reach.
    public var readPaths: [String]
    /// Empty hosts grants no network reach.
    public var hosts: [String]
    public var apps: [String]?

    public init(readPaths: [String] = [], hosts: [String] = [], apps: [String]? = nil) {
        self.readPaths = readPaths; self.hosts = hosts; self.apps = apps
    }
}

public struct SenseRecord: Codable, Sendable, Hashable {
    public var id: String
    public var corner: SenseCorner
    public var version: Int
    public var status: SenseStatus
    public var unavailableReason: String?
    public var language: SenseLanguage
    public var mode: SenseMode
    public var origin: SenseOrigin
    public var reach: SenseReach
    /// Retain entry names for bundle modules and portable exports; native senses have none.
    public var entry: String?
    public var candidateDigest: String?
    public var disabledBy: String?
    public var verbs: [String]
    public var createdAt: Date?
    public var enabledAt: Date?
    public var lastUsedAt: Date?
    public var uses: Int
    public var corrections: Int
    public var growthCostUSD: Double?
    /// Retain the triggering complaint so growth can be delivered durably.
    public var grownBecause: String?

    /// Shared verbs require a successful local read of this exact version; an act cannot establish that proof.
    public var verbsEnabled: Bool { status == .on && (origin != .shared || uses > 0) }

    public init(id: String, corner: SenseCorner, version: Int = 1, status: SenseStatus = .on,
                language: SenseLanguage, mode: SenseMode = .onCall, origin: SenseOrigin,
                reach: SenseReach = SenseReach(), entry: String?, verbs: [String] = [],
                createdAt: Date? = nil, enabledAt: Date? = nil, lastUsedAt: Date? = nil, uses: Int = 0, corrections: Int = 0,
                growthCostUSD: Double? = nil) {
        self.id = id; self.corner = corner; self.version = version; self.status = status
        self.language = language; self.mode = mode; self.origin = origin; self.reach = reach
        self.entry = entry; self.verbs = verbs; self.createdAt = origin == .builtIn ? nil : createdAt; self.enabledAt = enabledAt
        self.lastUsedAt = lastUsedAt; self.uses = uses; self.corrections = corrections
        self.growthCostUSD = growthCostUSD
    }

    private enum CodingKeys: String, CodingKey {
        case id, corner, version, status, unavailableReason, language, mode, origin, reach, entry
        case candidateDigest, disabledBy, verbs, createdAt, enabledAt, lastUsedAt, uses, corrections, growthCostUSD, grownBecause
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        corner = try fields.decode(SenseCorner.self, forKey: .corner)
        version = try fields.decode(Int.self, forKey: .version)
        status = try fields.decode(SenseStatus.self, forKey: .status)
        unavailableReason = try fields.decodeIfPresent(String.self, forKey: .unavailableReason)
        language = try fields.decode(SenseLanguage.self, forKey: .language)
        mode = try fields.decode(SenseMode.self, forKey: .mode)
        origin = try fields.decode(SenseOrigin.self, forKey: .origin)
        reach = try fields.decode(SenseReach.self, forKey: .reach)
        entry = try fields.decodeIfPresent(String.self, forKey: .entry)
        candidateDigest = try fields.decodeIfPresent(String.self, forKey: .candidateDigest)
        disabledBy = try fields.decodeIfPresent(String.self, forKey: .disabledBy)
        verbs = try fields.decode([String].self, forKey: .verbs)
        let created = try fields.decodeIfPresent(Date.self, forKey: .createdAt)
        createdAt = origin == .builtIn ? nil : created
        enabledAt = try fields.decodeIfPresent(Date.self, forKey: .enabledAt)
        lastUsedAt = try fields.decodeIfPresent(Date.self, forKey: .lastUsedAt)
        uses = try fields.decode(Int.self, forKey: .uses)
        corrections = try fields.decode(Int.self, forKey: .corrections)
        growthCostUSD = try fields.decodeIfPresent(Double.self, forKey: .growthCostUSD)
        grownBecause = try fields.decodeIfPresent(String.self, forKey: .grownBecause)
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(id, forKey: .id)
        try fields.encode(corner, forKey: .corner)
        try fields.encode(version, forKey: .version)
        try fields.encode(status, forKey: .status)
        try fields.encodeIfPresent(unavailableReason, forKey: .unavailableReason)
        try fields.encode(language, forKey: .language)
        try fields.encode(mode, forKey: .mode)
        try fields.encode(origin, forKey: .origin)
        try fields.encode(reach, forKey: .reach)
        try fields.encodeIfPresent(entry, forKey: .entry)
        try fields.encodeIfPresent(candidateDigest, forKey: .candidateDigest)
        try fields.encodeIfPresent(disabledBy, forKey: .disabledBy)
        try fields.encode(verbs, forKey: .verbs)
        if origin != .builtIn { try fields.encodeIfPresent(createdAt, forKey: .createdAt) }
        try fields.encodeIfPresent(enabledAt, forKey: .enabledAt)
        try fields.encodeIfPresent(lastUsedAt, forKey: .lastUsedAt)
        try fields.encode(uses, forKey: .uses)
        try fields.encode(corrections, forKey: .corrections)
        try fields.encodeIfPresent(growthCostUSD, forKey: .growthCostUSD)
        try fields.encodeIfPresent(grownBecause, forKey: .grownBecause)
    }
}
