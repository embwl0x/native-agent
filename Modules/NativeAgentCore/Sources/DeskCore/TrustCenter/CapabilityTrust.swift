import Foundation
import NativeAgentCore
import PersistenceCore

// Blueprint: | `CapabilityTrust.swift` | `CapabilityTrust`: checked capability trust/catalog values, scoring, evaluation and display projections |



public struct CapabilityTrustRoot: Sendable, Codable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var kind: String?
    public var fingerprint: String?
    public var status: String?
    public var createdAt: String?
    public var updatedAt: String?

    public init(
        id: String, name: String, kind: String? = nil, fingerprint: String? = nil,
        status: String? = nil, createdAt: String? = nil, updatedAt: String? = nil
    ) {
        self.id = id; self.name = name; self.kind = kind
        self.fingerprint = fingerprint; self.status = status
        self.createdAt = createdAt; self.updatedAt = updatedAt
    }
}

public struct CapabilityCatalogSource: Sendable, Codable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var kind: String?
    public var url: String?
    public var status: String?
    public var trustedRootId: String?
    public var lastCheckedAt: String?
    public var createdAt: String?
    public var updatedAt: String?

    public init(
        id: String, name: String, kind: String? = nil, url: String? = nil,
        status: String? = nil, trustedRootId: String? = nil,
        lastCheckedAt: String? = nil, createdAt: String? = nil, updatedAt: String? = nil
    ) {
        self.id = id; self.name = name; self.kind = kind; self.url = url
        self.status = status; self.trustedRootId = trustedRootId
        self.lastCheckedAt = lastCheckedAt; self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

extension CapabilityCatalogSource {
    public init(row: JSONValue) throws {
        let row = try JSONRow(row)
        self.init(
            id: try row.string("id"), name: try row.string("name"), kind: try row.optionalString("kind"),
            url: try row.optionalString("url"), status: try row.optionalString("status"),
            trustedRootId: try row.optionalString("trustedRootId"),
            lastCheckedAt: try row.optionalString("lastCheckedAt"),
            createdAt: try row.optionalString("createdAt"), updatedAt: try row.optionalString("updatedAt"))
    }
}

extension CapabilityTrustRoot {
    public init(row: JSONValue) throws {
        let row = try JSONRow(row)
        self.init(
            id: try row.string("id"), name: try row.string("name"), kind: try row.optionalString("kind"),
            fingerprint: try row.optionalString("fingerprint"), status: try row.optionalString("status"),
            createdAt: try row.optionalString("createdAt"), updatedAt: try row.optionalString("updatedAt"))
    }
}

public struct CapabilityTrustEvaluation: Sendable, Codable, Hashable {
    public var id: String
    public var name: String?
    public var trustScore: Double
    public var trustTier: String
    public var reasons: [String]
    public var createdAt: String?

    public init(
        id: String, name: String? = nil, trustScore: Double,
        trustTier: String, reasons: [String], createdAt: String? = nil
    ) {
        self.id = id; self.name = name; self.trustScore = trustScore
        self.trustTier = trustTier; self.reasons = reasons; self.createdAt = createdAt
    }
}


public enum CapabilityTrustError: Error, LocalizedError {
    case unknownCapability(String)
    case unavailable

    public var errorDescription: String? {
        switch self {
        case .unknownCapability(
            let id): return "capability_unknown: No capability matches '\(id)'. Use Capabilities > Refresh, then select a capability from the current list."
        case .unavailable: return """
            capability_status_unavailable: Checked connector-action status is unavailable. Ask NativeAgent's maintainer to repair the \
            capability-status wiring; evaluation cannot proceed without a complete checked snapshot.
            """
        }
    }
}


public struct CapabilityTrustScore: Sendable, Equatable {
    public let score: Double
    public let reasons: [String]
    public init(score: Double, reasons: [String]) {
        self.score = score; self.reasons = reasons
    }
}

public func scoreCapabilityRecord(_ record: [String: JSONValue]) -> CapabilityTrustScore {
    var score = 0.45
    var reasons = ["Base local capability record."]

    func present(_ key: String) -> Bool {
        record[key]?.isTruthy == true
    }

    if present("provenance") {
        score += 0.15
        reasons.append("Has provenance metadata.")
    }
    if present("signature") {
        score += 0.20
        reasons.append("Has signature metadata (not verified by this score).")
    }
    let status: String = {
        if case .string(let s)? = record["status"] { return s }
        return ""
    }()
    if ["active", "installed", "ready"].contains(status) {
        score += 0.10
        reasons.append("Currently active or installed.")
    }
    if present("lastUsedAt") || present("useCount") {
        score += 0.10
        reasons.append("Has usage metadata.")
    }
    let risk: String = {
        if case .string(let s)? = record["riskClass"] { return s }
        return ""
    }()
    if ["risky_tool", "external_write", "external_send"].contains(risk) {
        score -= 0.20
        reasons.append("Risk class requires extra approval.")
    }

    let clamped = max(0.0, min(1.0, score))
    let scaled = (clamped * 1000.0).rounded(.toNearestOrEven) / 1000.0
    return CapabilityTrustScore(score: scaled, reasons: reasons)
}

public func capabilityTrustTier(forScore score: Double) -> String {
    if score >= 0.75 { return "trusted" }
    if score >= 0.50 { return "review" }
    return "untrusted"
}


public struct CapabilityRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var sourceId: String?
    public var name: String?
    public var kind: String?
    public var status: String?
    public var description: String?
    public var userTitle: String?
    public var userLine: String?
    public var triggers: [String]?
    public var permissions: [String]?
    public var riskClass: String?
    public var autoload: Bool?
    public var useCount: Int?
    public var lastUsedAt: String?
    public var updatedAt: String?

    public init(
        id: String, sourceId: String? = nil, name: String? = nil,
        kind: String? = nil, status: String? = nil, description: String? = nil, userTitle: String? = nil, userLine: String? = nil,
        triggers: [String]? = nil, permissions: [String]? = nil,
        riskClass: String? = nil, autoload: Bool? = nil,
        useCount: Int? = nil, lastUsedAt: String? = nil, updatedAt: String? = nil
    ) {
        self.id = id; self.sourceId = sourceId; self.name = name
        self.kind = kind; self.status = status; self.description = description
        self.userTitle = userTitle; self.userLine = userLine
        self.triggers = triggers; self.permissions = permissions
        self.riskClass = riskClass; self.autoload = autoload
        self.useCount = useCount; self.lastUsedAt = lastUsedAt
        self.updatedAt = updatedAt
    }

    public init(catalogRow row: [String: JSONValue]) throws {
        let row = try JSONRow(.object(row))
        self.init(
            id: try row.string("id"), sourceId: try row.optionalString("sourceId"), name: try row.optionalString("name"),
            kind: try row.string("kind"), status: try row.optionalString("status"), description: try row.optionalString("description"),
            userTitle: try row.optionalString("userTitle"), userLine: try row.optionalString("userLine"), triggers: try row.optionalStrings("triggers"), permissions: try row.optionalStrings("permissions"),
            riskClass: try row.optionalString("riskClass"), autoload: try row.optionalBool("autoload"),
            useCount: try row.optionalInt("useCount"),
            lastUsedAt: try row.optionalString("lastUsedAt"), updatedAt: try row.optionalString("updatedAt")
        )
    }
}


public actor CapabilityTrust {
    private let dataRoot: URL
    private let clock: @Sendable () -> Date
    private let connectorActionStatuses: @Sendable () async throws -> [String: String]

    public init(
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        clock: @escaping @Sendable () -> Date = { Date() },
        connectorActionStatuses: @escaping @Sendable () async throws -> [String: String]
    ) {
        self.dataRoot = dataRoot
        self.clock = clock
        self.connectorActionStatuses = connectorActionStatuses
    }

    public func evaluate(capabilityId: String) async throws -> CapabilityTrustEvaluation {
        let nowISO = ManifestSigner.isoTimestamp(clock())
        let records = try await capabilityRecordsFull(
            dataRoot: dataRoot,
            nowISO: nowISO,
            connectorActionStatuses: connectorActionStatuses
        )
        let match = records.first { rec in
            let id = rec["id"]?.stringValue ?? ""
            let sid = rec["sourceId"]?.stringValue ?? ""
            return id == capabilityId || sid == capabilityId
        }
        guard let record = match else {
            throw CapabilityTrustError.unknownCapability(capabilityId)
        }
        let trust = scoreCapabilityRecord(record)
        let tier = capabilityTrustTier(forScore: trust.score)
        return CapabilityTrustEvaluation(
            id: record["id"]?.stringValue ?? capabilityId,
            name: record["name"]?.stringValue,
            trustScore: trust.score,
            trustTier: tier,
            reasons: trust.reasons,
            createdAt: nowISO
        )
    }
}

extension CapabilityRecord {
    public static func sentenceCase(_ title: String) -> String {
        var words = title.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        let later = words.dropFirst().filter { $0.first?.isLetter == true && !smallWords.contains($0) }
        let capitalised = later.filter { $0.first?.isUppercase == true }
        let isTitleCase = !later.isEmpty && capitalised.count * 2 >= later.count
        if isTitleCase {
            for index in words.indices.dropFirst() {
                let word = words[index]
                guard word.first?.isUppercase == true else { continue }
                let keeps = properNouns.contains(word)
                    || word.dropFirst().contains(where: { $0.isUppercase || $0.isNumber })
                    || !word.allSatisfy(\.isLetter)
                if !keeps { words[index] = word.lowercased() }
            }
        }
        if let first = words.first, let letter = first.first, letter.isLowercase,
           !first.dropFirst().contains(where: \.isUppercase) {
            words[0] = letter.uppercased() + first.dropFirst()
        }
        return words.joined(separator: " ")
    }

    private static let properNouns: Set<String> = [
        "X", "I", "Mac", "Slack", "Notion", "Gmail", "Google", "Telegram", "Apple",
        "Spotlight", "Safari", "Chrome", "Finder", "Shortcuts", "Calendar",
        "Swift", "Python", "Markdown", "Codex", "Claude",
    ]

    private static let smallWords: Set<String> = [
        "a", "an", "and", "as", "at", "by", "for", "from", "in", "of", "on", "or", "the", "to", "via", "with",
    ]
}
