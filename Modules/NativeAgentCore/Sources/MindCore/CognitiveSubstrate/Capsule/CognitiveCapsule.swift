import NativeAgentShared
import Foundation
import NativeAgentCore
import SenseCore
import PersistenceCore
// Blueprint: | `CognitiveCapsule.swift` | Prompt capsule, pinned request and felt frame |

public struct CognitiveCapsuleRequest: Sendable, Equatable {
    public var surface: String
    public var userMessage: String
    public var sessionId: String?
    public var mode: CognitiveCapsuleMode
    public var maximumCharacters: Int?
    public var organismProjection: OrganismReadout?
    public var toward: OrganismTowardRead?
    public var allowNonLiveProjection: Bool
    public var turnKind: CognitiveTurnKind?
    public var fromUser: Bool
    public var previousUserTurnAt: Date?
    public var usualQuietSincePreviousUserTurn: TimeInterval = 0
    public var speaker: String?

    public var resolvedTurnKind: CognitiveTurnKind {
        turnKind ?? .debug
    }
    public init(
        surface: String,
        userMessage: String,
        sessionId: String? = nil,
        mode: CognitiveCapsuleMode = .inspectOnly,
        maximumCharacters: Int? = nil,
        organismProjection: OrganismReadout? = nil,
        toward: OrganismTowardRead? = nil,
        allowNonLiveProjection: Bool = false,
        turnKind: CognitiveTurnKind? = nil,
        fromUser: Bool = false,
        previousUserTurnAt: Date? = nil,
        speaker: String? = nil
    ) {
        self.surface = surface
        self.userMessage = userMessage
        let trimmedSession = sessionId?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sessionId = trimmedSession?.isEmpty == true ? nil : trimmedSession
        self.mode = mode
        self.maximumCharacters = maximumCharacters
        self.organismProjection = organismProjection
        self.toward = toward
        self.allowNonLiveProjection = allowNonLiveProjection
        self.turnKind = turnKind
        self.fromUser = fromUser
        self.previousUserTurnAt = previousUserTurnAt
        self.speaker = speaker
    }
}
public struct CognitiveFeelingFrame: Sendable, Equatable {
    public static let header = "How you feel:"
    public let paragraph: String
    public let words: [String]

    public var promptText: String { Self.header + "\n" + paragraph }

    public init(paragraph: String, words: [String]) {
        self.paragraph = paragraph
        self.words = words
    }
}

public struct CognitiveCapsule: Sendable, Equatable {
    public var generatedAt: Date
    public var mode: CognitiveCapsuleMode
    public var dynamicContext: String
    public var provenanceNodeIds: [UUID]
    public var sourcePeerIds: [String]?
    public var truncated: Bool
    public var feelingFrame: CognitiveFeelingFrame?

    public var combined: String {
        dynamicContext.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    public init(
        generatedAt: Date,
        mode: CognitiveCapsuleMode,
        dynamicContext: String,
        provenanceNodeIds: [UUID],
        truncated: Bool,
        sourcePeerIds: [String]? = nil,
        feelingFrame: CognitiveFeelingFrame? = nil
    ) {
        self.generatedAt = generatedAt
        self.mode = mode
        self.dynamicContext = dynamicContext
        self.provenanceNodeIds = provenanceNodeIds
        self.sourcePeerIds = sourcePeerIds
        self.truncated = truncated
        self.feelingFrame = feelingFrame
    }
}
