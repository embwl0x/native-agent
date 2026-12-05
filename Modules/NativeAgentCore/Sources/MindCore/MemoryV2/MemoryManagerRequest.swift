import Foundation
import NativeAgentShared
import CoreFoundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore
// Blueprint: | `MemoryManagerRequest.swift` | Grounding input and held memory for after-turn judgment |

public struct MemoryManagerExistingMemory: Sendable, Equatable {
    public let id: String
    public let content: String
    public let correctionSubject: String?
    public let kind: String?
    public init(id: String, content: String, correctionSubject: String? = nil, kind: String? = nil) {
        self.id = id
        self.content = content
        self.correctionSubject = correctionSubject
        self.kind = kind
    }
}

public struct MemoryManagerRequest: Sendable, Equatable {
    public enum Origin: String, Sendable, Equatable {
        case person, peer, agent

        init?(recordedPrincipal: String?) {
            switch recordedPrincipal {
            case "person": self = .person
            case "self": self = .agent
            case "agent:unknown": return nil
            case let principal? where principal.hasPrefix("agent:"): self = .peer
            default: return nil
            }
        }
    }

    public let userMessage: String
    public let assistantMessage: String
    public let origin: Origin?
    public let turnId: String?
    public let careWake: Bool
    public let existing: [MemoryManagerExistingMemory]
    public let standing: Int
    /// Pending rows shown in the prompt and used to resolve update targets before meaning is written. Never reconstructed on replay.
    public let pendingTargets: [MemoryManagerExistingMemory]
    public let personName: String?
    public let standingAgent: Bool
    public let appAuthored: Bool
    public let took: String?
    public let occurredAt: Date?
    public let personWords: String
    public let openMoments: [DeskItem]
    public let completedActs: [MemoryManagerAct]
    /// A failed evidence read is disclosed to interpretation; it cannot hold the user's words unjudged.
    public let completedActsUnavailable: String?
    /// The agent's reply on this turn reached a person; only then can it prove a deed that is itself saying something to them.
    public let replyDelivered: Bool
    public let personReplyAt: Date?
    /// A turn without an incoming message from someone, judged for settlement alone: only what it settled is kept, never memories, promises or
    /// cares.
    public let settlesOnly: Bool

    public init(
        userMessage: String,
        assistantMessage: String,
        existing: [MemoryManagerExistingMemory] = [],
        standing: Int = 0,
        pendingTargets: [MemoryManagerExistingMemory] = [],
        personName: String? = nil,
        standingAgent: Bool = false,
        appAuthored: Bool = false,
        took: String? = nil,
        occurredAt: Date? = nil,
        personWords: String = "",
        openMoments: [DeskItem] = [],
        completedActs: [MemoryManagerAct] = [],
        completedActsUnavailable: String? = nil,
        replyDelivered: Bool = false,
        settlesOnly: Bool = false,
        personReplyAt: Date? = nil,
        origin: Origin? = nil,
        turnId: String? = nil,
        careWake: Bool = false
    ) {
        self.userMessage = userMessage
        self.assistantMessage = assistantMessage
        self.origin = origin
        self.turnId = turnId
        self.careWake = careWake
        self.existing = existing
        self.standing = standing
        self.pendingTargets = pendingTargets
        self.personName = personName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? personName : nil
        self.standingAgent = standingAgent
        self.appAuthored = appAuthored
        self.took = took
        self.occurredAt = occurredAt
        self.personWords = personWords
        self.openMoments = openMoments
        self.completedActs = completedActs
        self.completedActsUnavailable = completedActsUnavailable
        self.replyDelivered = replyDelivered
        self.settlesOnly = settlesOnly
        self.personReplyAt = personReplyAt
    }
}
