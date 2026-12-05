import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ContextSurface.swift` | Context surface, source and atom kinds and authority ordering |

public struct ContextSurface: RawRepresentable, Codable, Hashable, Sendable, Comparable {
    public let rawValue: String

    /// Normalize surface IDs at construction, including decoding, so persisted and requested IDs intersect.
    public init(rawValue: String) {
        let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.isEmpty { self.rawValue = "unknown"; return }
        if normalized == "agent-bridge" {
            self.rawValue = "bridge"
            return
        }
        // Studio Wander shares the workshop kernel and local-private sources while retaining its `studio_wander` route.
        if normalized == "studio_wander" {
            self.rawValue = WorkshopSurfaceVocabulary.canonical
            return
        }
        self.rawValue = normalized
    }

    public static let chat = ContextSurface(rawValue: "chat")
    public static let telegram = ContextSurface(rawValue: "telegram")
    public static let ios = ContextSurface(rawValue: "ios")
    public static let slack = ContextSurface(rawValue: "slack")
    public static let workshop = ContextSurface(rawValue: WorkshopSurfaceVocabulary.canonical)
    public static let bridge = ContextSurface(rawValue: "bridge")
    /// Standing bots use the agent's Trust.
    public static let bot = ContextSurface(rawValue: "bot")

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum ContextSourceKind: String, Codable, CaseIterable, Sendable {
    case persona
    case memory
    case skill
    case desk
    case dream
    case project
    case capability
    case other
}

public enum ContextAtomKind: String, Codable, CaseIterable, Sendable {
    case identity
    case relationship
    case correction
    case instruction
    case fact
    case memory
    case procedure
    case evidence
    case news
    case project
    case capability
    case runtimeTruth = "runtime_truth"
    case other
}

public enum ContextAuthority: String, Codable, CaseIterable, Sendable {
    case identity
    case explicitCorrection = "explicit_correction"
    case canonical
    case approved
    case inferred
    case external

    public var rank: Int {
        switch self {
        case .identity: 6
        case .explicitCorrection: 5
        case .canonical: 4
        case .approved: 3
        case .inferred: 2
        case .external: 1
        }
    }
}
