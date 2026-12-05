import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ContextTurnRequest.swift` | Admitted context request inputs and query identity |

public struct ContextTurnRequest: Sendable, Equatable {
    public let surface: ContextSurface
    public let origin: ContextOriginClass
    public let userMessage: String
    public let personaIDHint: String?
    public let sessionID: String?
    public let recentTurns: [String]
    /// Retained transcript exchanges, oldest first; each holds its user words. Empty exchanges still count toward rest, independently of delivery.
    public let recentExchanges: [[String]]
    public let activeTask: String?
    public let unresolvedQuestion: String?
    public let goal: String?
    public let cognitiveActivation: [ContextAtomID: Double]
    public let suppressedAtomIDs: Set<ContextAtomID>
    public let queryEmbedding: ContextQueryEmbeddingValue?
    public let allowedPrivacy: Set<ContextPrivacy>
    public let permissionLabels: Set<String>
    public let characterBudget: Int
    /// Retry only `mandatoryBudgetExceeded`, within this ceiling; default to the ordinary budget for strict callers.
    public let maximumCharacterBudget: Int
    /// Reserve ranked-context room so accumulated mandatory corrections cannot crowd out relevant memory and tasks.
    public let postMandatoryCharacterReserve: Int
    public let userMemoryCore: [String]
    public let memoryRecallEnabled: Bool
    /// Publish expansion pointers for every body the caller truncates; zero means whole-body rendering without truncation pointers.
    public let packetAtomExpandThresholdChars: Int
    public let memoryAtomRowLimit: Int?
    /// The turn's own frozen instant, for presentation only. Selection keeps the need's time bucket, so this never enters a fingerprint.
    public let turnTime: Date

    public init(
        surface: ContextSurface,
        origin: ContextOriginClass,
        userMessage: String,
        personaIDHint: String? = nil,
        sessionID: String? = nil,
        recentTurns: [String] = [],
        recentExchanges: [[String]] = [],
        activeTask: String? = nil,
        unresolvedQuestion: String? = nil,
        goal: String? = nil,
        cognitiveActivation: [ContextAtomID: Double] = [:],
        suppressedAtomIDs: Set<ContextAtomID> = [],
        queryEmbedding: ContextQueryEmbeddingValue? = nil,
        allowedPrivacy: Set<ContextPrivacy> = [.localPrivate, .trustedRemote, .publicSafe],
        permissionLabels: Set<String> = [],
        characterBudget: Int = 6_000,
        maximumCharacterBudget: Int? = nil,
        postMandatoryCharacterReserve: Int = 0,
        userMemoryCore: [String],
        memoryRecallEnabled: Bool = true,
        packetAtomExpandThresholdChars: Int = 0,
        memoryAtomRowLimit: Int? = nil,
        turnTime: Date
    ) {
        self.surface = surface
        self.origin = origin
        self.userMessage = userMessage
        self.personaIDHint = personaIDHint
        self.sessionID = sessionID
        self.recentTurns = recentTurns
        self.recentExchanges = recentExchanges
        self.activeTask = activeTask
        self.unresolvedQuestion = unresolvedQuestion
        self.goal = goal
        self.cognitiveActivation = cognitiveActivation
        self.suppressedAtomIDs = suppressedAtomIDs
        self.queryEmbedding = queryEmbedding
        self.allowedPrivacy = allowedPrivacy
        self.permissionLabels = permissionLabels
        self.characterBudget = max(1, characterBudget)
        self.maximumCharacterBudget = max(
            self.characterBudget,
            maximumCharacterBudget ?? self.characterBudget
        )
        self.postMandatoryCharacterReserve = max(0, postMandatoryCharacterReserve)
        self.userMemoryCore = userMemoryCore
        self.memoryRecallEnabled = memoryRecallEnabled
        self.packetAtomExpandThresholdChars = max(0, packetAtomExpandThresholdChars)
        self.memoryAtomRowLimit = memoryAtomRowLimit.map { max(0, $0) }
        self.turnTime = turnTime
    }
}
