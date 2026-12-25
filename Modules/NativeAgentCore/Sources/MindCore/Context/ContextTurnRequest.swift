import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `ContextTurnRequest.swift` | Admitted context with its original message, optional recall subject, semantic query and the memories that asks like this one stood on or passed over |

public struct ContextTurnRequest: Sendable, Equatable {
    public let surface: ContextSurface
    public let origin: ContextOriginClass
    public let userMessage: String
    public let recallSubject: String?
    public let personaIDHint: String?
    public let sessionID: String?
    public let recentTurns: [String]
    public let activeTask: String?
    public let unresolvedQuestion: String?
    public let goal: String?
    public let cognitiveActivation: [ContextAtomID: Double]
    public let suppressedAtomIDs: Set<ContextAtomID>
    public let queryEmbedding: ContextQueryEmbeddingValue?
    public let allowedPrivacy: Set<ContextPrivacy>
    public let permissionLabels: Set<String>
    public let characterBudget: Int
    public let maximumCharacterBudget: Int
    public let postMandatoryCharacterReserve: Int
    public let carriedMemoryIDs: Set<String>
    public let memoryRecallEnabled: Bool
    public let associationsEnabled: Bool
    public let livedRecallEnabled: Bool
    public let packetAtomExpandThresholdChars: Int
    public let memoryAtomRowLimit: Int?
    public let turnTime: Date
    package let pointsBack: Bool
    package var served = ServedAsks.Near()

    public init(
        surface: ContextSurface,
        origin: ContextOriginClass,
        userMessage: String,
        recallSubject: String? = nil,
        personaIDHint: String? = nil,
        sessionID: String? = nil,
        recentTurns: [String] = [],
        pointsBack: Bool = false,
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
        carriedMemoryIDs: Set<String>,
        memoryRecallEnabled: Bool = true,
        associationsEnabled: Bool,
        livedRecallEnabled: Bool = false,
        packetAtomExpandThresholdChars: Int = 0,
        memoryAtomRowLimit: Int? = nil,
        turnTime: Date
    ) {
        self.surface = surface
        self.origin = origin
        self.userMessage = userMessage
        self.recallSubject = recallSubject
        self.personaIDHint = personaIDHint
        self.sessionID = sessionID
        self.recentTurns = recentTurns
        self.pointsBack = pointsBack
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
        self.carriedMemoryIDs = carriedMemoryIDs
        self.memoryRecallEnabled = memoryRecallEnabled
        self.associationsEnabled = memoryRecallEnabled && associationsEnabled
        self.livedRecallEnabled = self.associationsEnabled && livedRecallEnabled
        self.packetAtomExpandThresholdChars = max(0, packetAtomExpandThresholdChars)
        self.memoryAtomRowLimit = memoryAtomRowLimit.map { max(0, $0) }
        self.turnTime = turnTime
    }
}
