import Foundation
import NativeAgentShared
import PersistenceCore

// Blueprint: | `CognitiveLivedMoment.swift` | Lived moment input, interpretation part progress and journal ports |

public enum CognitiveMomentState: String, Codable, Sendable, Equatable {
    case owed
    case meant
    case lived
    case refused
}

public enum AfterTurnPart: String, Codable, Sendable, CaseIterable, Hashable {
    case caring, affect, cares, promises, settled, memories, leaned

    package static let cognition: [Self] = [.caring, .affect, .cares]
    package static let judged = allCases.filter { $0 != .leaned }
}

public struct CognitiveMomentPartProgress: Codable, Sendable {
    public var sequence: UInt64?
    public var settled = false
    package var legacy: Bool? = nil
}

package struct CognitiveFoldStamp: Sendable {
    let sequence: UInt64
    let pending: Set<UInt64>?

    package init(sequence: UInt64, pending: Set<UInt64>? = nil) {
        self.sequence = sequence
        self.pending = pending
    }

    func applied(legacy: UInt64?, receipts: Set<UInt64>?) -> Bool {
        if pending == nil { return (legacy ?? 0) >= sequence }
        return receipts?.contains(sequence) == true
    }

    func recording(in receipts: Set<UInt64>?) -> Set<UInt64> {
        (receipts ?? []).intersection(pending ?? []).union([sequence])
    }
}

public struct CognitiveCareWake: Codable, Sendable, Equatable {
    public var careID: UUID
    public var watch: String
    public var at: Date

    public init(careID: UUID, watch: String, at: Date) {
        self.careID = careID
        self.watch = watch
        self.at = at
    }

    var key: String { watch + "|" + careID.uuidString }
}

public struct CognitiveMomentTurn: Codable, Sendable, Equatable {
    public var sessionId: String
    public var surface: String
    public var user: String
    public var asked: String
    public var assistant: String
    public var turnId: String?
    public var runId: String?
    public var messageId: String?
    public var occurredAt: Date?
    public var repliedAt: Date?
    public var took: String?
    public var standingAgentName: String?
    public var envelope: JSONValue?
    public var elevatedSources: [String]?
    public var originPrincipal: String?
    package var ownWork: Bool?
    public var userSpeakerAttested: Bool?
    public var attribution: MessageAttribution?
    public var carriedSources: [String]?
    public var fileAccessCeiling: ICloudChatFileAccessPolicy.Ceiling?
    public var careWakes: [CognitiveCareWake]?
    public var settlesOnly: Bool?
    public var recalled: ShownRecall?

    public var isCareWake: Bool {
        sessionId == Happening.stream && careWakes?.isEmpty == false
            && !assistant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public init(sessionId: String, surface: String, user: String, asked: String, assistant: String,
                turnId: String? = nil, runId: String? = nil, messageId: String? = nil,
                occurredAt: Date? = nil, repliedAt: Date? = nil, took: String? = nil, standingAgentName: String? = nil,
                envelope: JSONValue? = nil,
                elevatedSources: [String]? = nil, originPrincipal: String? = nil, userSpeakerAttested: Bool? = nil,
                attribution: MessageAttribution? = nil,
                carriedSources: [String]? = nil, careWakes: [CognitiveCareWake]? = nil,
                fileAccessCeiling: ICloudChatFileAccessPolicy.Ceiling? = nil) {
        self.sessionId = sessionId
        self.surface = surface
        self.user = user
        self.asked = asked
        self.assistant = assistant
        self.turnId = turnId
        self.runId = runId
        self.messageId = messageId
        self.occurredAt = occurredAt
        self.repliedAt = repliedAt
        self.took = took
        self.standingAgentName = standingAgentName
        self.envelope = envelope
        self.elevatedSources = elevatedSources
        self.originPrincipal = originPrincipal
        self.userSpeakerAttested = userSpeakerAttested
        self.attribution = attribution
        self.carriedSources = carriedSources
        self.fileAccessCeiling = fileAccessCeiling
        self.careWakes = careWakes
    }

    public var momentID: String? {
        if settlesOnly == true {
            guard let turnId, !turnId.isEmpty else { return nil }
            return CognitiveLivedMoment.settlementID(sessionId: sessionId, turnId: turnId)
        }
        guard let messageId, !messageId.isEmpty else { return nil }
        return CognitiveLivedMoment.turnID(sessionId: sessionId, messageId: messageId)
    }

    public var origin: AfterTurnOrigin? {
        guard let messageId else { return nil }
        var origin = AfterTurnOrigin(sessionId: sessionId, runId: runId, messageId: messageId,
                                     occurredAt: occurredAt, userMessage: asked, attribution: attribution)
        origin.took = took
        origin.careWakes = careWakes
        return origin
    }
}

public struct CognitiveDeferredTurnRecord: Codable, Sendable, Equatable {
    public var event: CognitiveEvent
    public var endedAt: Date?
    public var caring: CaringAppraisalRequest?
    public var admittedLive: Bool?
    public var completionNodeKey: String?
    public var completionRecordedAt: Date?
    public var completionSessionId: String?
    public var outcomeKey: String?
    public var mindEpoch: UInt64
    public var bodyEpoch: UInt64

    public init(event: CognitiveEvent, caring: CaringAppraisalRequest?, admittedLive: Bool = false,
                completionNodeKey: String? = nil, completionRecordedAt: Date? = nil,
                completionSessionId: String? = nil, outcomeKey: String? = nil,
                mindEpoch: UInt64 = 0, bodyEpoch: UInt64 = 0) {
        self.event = event
        self.caring = caring
        self.admittedLive = admittedLive
        self.completionNodeKey = completionNodeKey
        self.completionRecordedAt = completionRecordedAt
        self.completionSessionId = completionSessionId
        self.outcomeKey = outcomeKey
        self.mindEpoch = mindEpoch
        self.bodyEpoch = bodyEpoch
    }
}

public struct CognitiveMomentInput: Codable, Sendable, Equatable {
    public var turn: CognitiveMomentTurn?
    public var deferred: CognitiveDeferredTurnRecord?
    public var factsOnly: Bool?
    public var folded: UInt64?

    public init(turn: CognitiveMomentTurn? = nil, deferred: CognitiveDeferredTurnRecord? = nil,
                factsOnly: Bool? = nil, folded: UInt64? = nil) {
        self.turn = turn
        self.deferred = deferred
        self.factsOnly = factsOnly
        self.folded = folded
    }
}

public struct CognitiveLivedMoment: Codable, Sendable {
    public var id: String
    public var life: String
    public var kind: String
    public var livedAt: Date
    public var acceptedAt: Date
    public var state: CognitiveMomentState
    public var foldSeq: UInt64?
    public var mindEpoch: UInt64
    public var bodyEpoch: UInt64
    public var input: CognitiveMomentInput?
    public var recovery: JSONValue?
    public var partProgress: [AfterTurnPart: CognitiveMomentPartProgress] = [:]
    public var meaning: JSONValue?

    public init(id: String, life: String, kind: String, livedAt: Date, acceptedAt: Date,
                state: CognitiveMomentState = .owed, foldSeq: UInt64? = nil,
                mindEpoch: UInt64, bodyEpoch: UInt64, input: CognitiveMomentInput? = nil,
                meaning: JSONValue? = nil) {
        self.id = id
        self.life = life
        self.kind = kind
        self.livedAt = livedAt
        self.acceptedAt = acceptedAt
        self.state = state
        self.foldSeq = foldSeq
        self.mindEpoch = mindEpoch
        self.bodyEpoch = bodyEpoch
        self.input = input
        self.meaning = meaning
    }

    public static func turnID(sessionId: String, messageId: String) -> String {
        ["turn", sessionId, messageId].map { "\($0.utf8.count):\($0)" }.joined()
    }

    public static func settlementID(sessionId: String, turnId: String) -> String {
        ["settles", sessionId, turnId].map { "\($0.utf8.count):\($0)" }.joined()
    }
}

public enum LivedMomentPreparationFailure: Error, LocalizedError, Sendable {
    case record(String), embedding(String), local(String)

    public var errorDescription: String? {
        switch self {
        case .record(let words), .embedding(let words), .local(let words): return words
        }
    }
}

public struct LivedMomentDoor: Sendable {
    public var saveRecovery: @Sendable (String, JSONValue, String?) async throws -> Void
    public var routeAnswer: @Sendable (String) async throws -> String?
    public var dataRoot: URL
    public var recordOwed: @Sendable (CognitiveMomentTurn) async -> String?
    public var prepare: @Sendable (_ moment: String, _ origin: AfterTurnOrigin, _ reply: String, _ judging: Set<AfterTurnPart>) async throws
        -> AfterTurnContext
    public var meant: @Sendable (_ moment: String, _ meaning: JSONValue, _ answered: String?) async -> Bool
    public var settlePart: @Sendable (_ moment: String, _ part: AfterTurnPart) async throws -> Void
    public var stillShown: @Sendable (_ memories: [RecalledMemory], _ surface: String) async throws -> [ContextAtomID: String]
    public var markRecalled: @Sendable (_ moment: String, _ turn: String?, _ session: String, _ surface: String, _ use: RecalledUse) async throws -> Void
    public var lived: @Sendable (_ moment: String) async -> Void
    public var refuse: @Sendable (_ moment: String, _ reason: String) async -> Void
    public var waiting: @Sendable () async -> [CognitiveLivedMoment]?
    public var unlived: @Sendable () async -> [CognitiveLivedMoment]?
    public var moment: @Sendable (_ moment: String) async -> CognitiveLivedMoment?

    public init(
        dataRoot: URL,
        saveRecovery: @escaping @Sendable (String, JSONValue, String?) async throws -> Void,
        routeAnswer: @escaping @Sendable (String) async throws -> String?,
        recordOwed: @escaping @Sendable (CognitiveMomentTurn) async -> String?,
        prepare: @escaping @Sendable (String, AfterTurnOrigin, String, Set<AfterTurnPart>) async throws -> AfterTurnContext,
        meant: @escaping @Sendable (String, JSONValue, String?) async -> Bool,
        settlePart: @escaping @Sendable (String, AfterTurnPart) async throws -> Void,
        stillShown: @escaping @Sendable ([RecalledMemory], String) async throws -> [ContextAtomID: String],
        markRecalled: @escaping @Sendable (String, String?, String, String, RecalledUse) async throws -> Void,
        lived: @escaping @Sendable (String) async -> Void,
        refuse: @escaping @Sendable (String, String) async -> Void,
        waiting: @escaping @Sendable () async -> [CognitiveLivedMoment]?,
        unlived: @escaping @Sendable () async -> [CognitiveLivedMoment]?,
        moment: @escaping @Sendable (String) async -> CognitiveLivedMoment?
    ) {
        self.saveRecovery = saveRecovery
        self.routeAnswer = routeAnswer
        self.dataRoot = dataRoot
        self.recordOwed = recordOwed
        self.prepare = prepare
        self.meant = meant
        self.settlePart = settlePart
        self.stillShown = stillShown
        self.markRecalled = markRecalled
        self.lived = lived
        self.refuse = refuse
        self.waiting = waiting
        self.unlived = unlived
        self.moment = moment
    }
}
