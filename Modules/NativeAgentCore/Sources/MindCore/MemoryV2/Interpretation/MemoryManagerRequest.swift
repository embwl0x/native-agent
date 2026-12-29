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
    let limit: JSONValue?
    package var wording: String { MemoryLimit.wording(content, limit: limit) }
    public let correctionSubject: String?
    public let kind: String?
    public init(id: String, content: String, correctionSubject: String? = nil, kind: String? = nil, metadata: JSONValue? = nil) {
        self.id = id
        self.content = content
        self.limit = metadata?.objectValue?[MemoryLimit.key]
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
    public let attribution: MessageAttribution?
    public let turnId: String?
    public let careWake: Bool
    public let existing: [MemoryManagerExistingMemory]
    public let standing: Int
    public let pendingTargets: [MemoryManagerExistingMemory]
    public let personName: String?
    public let standingAgent: Bool
    public let appAuthored: Bool
    public let took: String?
    public let occurredAt: Date?
    public let personWords: String
    public let openMoments: [DeskItem]
    public let openMomentsUnavailable: String?
    package let promisePopulation: String
    public let completedActs: [MemoryManagerAct]
    public let completedActsUnavailable: String?
    public let replyDelivered: Bool
    package let callerReply: String?
    public let personReplyAt: Date?
    public let settlesOnly: Bool
    public let judgmentRejections: [AfterTurnPart: String]
    package let blockedJudgments: [AfterTurnPart: String]
    package let recalled: AskedRecall?

    package func judges(_ part: AfterTurnPart) -> Bool {
        guard blockedJudgments[part] == nil, judgmentRejections.isEmpty || judgmentRejections[part] != nil else { return false }
        if settlesOnly { return part == .settled }
        return careWake ? part == .cares || part == .affect || part == .settled : part != .leaned
    }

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
        openMomentsUnavailable: String? = nil,
        priorSettlements: [MemoryManagerSettlement] = [],
        completedActs: [MemoryManagerAct] = [],
        completedActsUnavailable: String? = nil,
        replyDelivered: Bool = false,
        callerReply: String? = nil,
        settlesOnly: Bool = false,
        personReplyAt: Date? = nil,
        origin: Origin? = nil,
        attribution: MessageAttribution? = nil,
        turnId: String? = nil,
        careWake: Bool = false,
        judgmentRejections: [AfterTurnPart: String] = [:],
        blockedJudgments: [AfterTurnPart: String] = [:],
        recalled: AskedRecall? = nil
    ) {
        self.userMessage = userMessage
        self.assistantMessage = assistantMessage
        switch attribution?.speaker {
        case .owner, .person: self.origin = .person
        case .peer, .helper: self.origin = .peer
        case .myself, .body: self.origin = .agent
        case .unknown: self.origin = nil
        case nil: self.origin = origin
        }
        self.attribution = attribution
        self.turnId = turnId
        self.careWake = careWake
        self.judgmentRejections = judgmentRejections
        self.blockedJudgments = blockedJudgments
        self.recalled = recalled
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
        self.promisePopulation = MemoryManagerPromise.population(openMoments, including: priorSettlements)
        self.openMomentsUnavailable = openMomentsUnavailable
        self.completedActs = completedActs
        self.completedActsUnavailable = completedActsUnavailable
        self.replyDelivered = replyDelivered
        self.callerReply = callerReply
        self.settlesOnly = settlesOnly
        self.personReplyAt = personReplyAt
    }
}
