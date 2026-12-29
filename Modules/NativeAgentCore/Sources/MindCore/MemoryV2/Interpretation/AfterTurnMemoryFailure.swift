import Foundation
import PersistenceCore
// Blueprint: | `AfterTurnMemoryFailure.swift` | Checked after-turn interpretation and storage failure |

public struct AfterTurnMemoryFailure: Error, LocalizedError, Codable, Sendable, Hashable {
    public enum Reason: String, Codable, Sendable, Hashable {
        case deadline, cancelled, provider, invalidJSON, missingSections
        case invalidCaring, invalidAffect, invalidMemories, invalidCares
        case authExpired, codexCLISessionExpired, rateLimited, overloaded, contextTooLong
        case network, outputLimit, refused, requestRejected, invalidProviderResponse, routingUnavailable, modelUnavailable, trustUnavailable

        package var isJudgmentRejection: Bool {
            Self.judgmentRejections.contains(self)
        }

        package var isAboutTheReading: Bool {
            isJudgmentRejection || [.contextTooLong, .outputLimit, .refused, .requestRejected, .invalidProviderResponse].contains(self)
        }

        static let judgmentRejections: Set<Self> = [.invalidJSON, .missingSections, .invalidCaring, .invalidAffect, .invalidMemories, .invalidCares]
    }
    public let reason: Reason
    public let recovery: String
    public let model: String?
    public let surface: String
    public let at: Date
    public let validationDetail: String?

    public init(reason: Reason, recovery: String, model: String?, surface: String, at: Date = Date(), validationDetail: String? = nil) {
        self.reason = reason
        self.recovery = recovery
        self.model = model
        self.surface = surface
        self.at = at
        self.validationDetail = validationDetail
    }

    public var errorDescription: String? { detail }

    public var detail: String {
        "After-turn memory failed: \(reason.rawValue). \(recovery) No new memory was saved from this pass."
    }

    public var interpretationFailure: AfterTurnInterpretationFailure {
        switch reason {
        case .deadline: return .deadline
        case .cancelled: return .cancellation
        case .authExpired, .codexCLISessionExpired: return .authentication
        case .invalidJSON, .missingSections: return .envelope
        case .invalidCaring: return .caring
        case .invalidAffect: return .affect
        case .invalidMemories: return .memories
        case .invalidCares: return .cares
        default: return .provider
        }
    }
}

public enum AfterTurnInterpretationFailure: String, Error, Sendable {
    case provider, authentication, deadline, cancellation
    case envelope, caring, affect, memories, cares
}
