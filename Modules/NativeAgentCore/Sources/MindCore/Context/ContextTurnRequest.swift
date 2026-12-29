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
    public let activeTask: String?
    public let unresolvedQuestion: String?
    public let goal: String?
    public let sourceActivation: [ContextSourceID: Double]
    public let suppressedSourceIDs: Set<ContextSourceID>
    public let suppressedAtomIDs: Set<ContextAtomID>
    public let exchangesInFront: Set<String>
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
    package let saysLittle: Bool
    package let wordRarity: [String: Double]
    package var served = ServedAsks.Near()

    public init(
        surface: ContextSurface,
        origin: ContextOriginClass,
        userMessage: String,
        recallSubject: String? = nil,
        personaIDHint: String? = nil,
        sessionID: String? = nil,
        saysLittle: Bool = false,
        wordRarity: [String: Double] = [:],
        activeTask: String? = nil,
        unresolvedQuestion: String? = nil,
        goal: String? = nil,
        sourceActivation: [ContextSourceID: Double] = [:],
        suppressedSourceIDs: Set<ContextSourceID> = [],
        suppressedAtomIDs: Set<ContextAtomID> = [],
        exchangesInFront: Set<String> = [],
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
        self.saysLittle = saysLittle
        self.wordRarity = wordRarity
        self.activeTask = activeTask
        self.unresolvedQuestion = unresolvedQuestion
        self.goal = goal
        self.sourceActivation = sourceActivation
        self.suppressedSourceIDs = suppressedSourceIDs
        self.suppressedAtomIDs = suppressedAtomIDs
        self.exchangesInFront = exchangesInFront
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

    func attention(in generation: ContextStoredGeneration, learned: [ContextAtomID: Double])
        -> (suppressed: Set<ContextAtomID>, activation: [ContextAtomID: Double]) {
        var suppressed = suppressedAtomIDs
        for source in suppressedSourceIDs {
            for atom in generation.atoms(sourceID: source) where atom.validToGeneration == nil { suppressed.insert(atom.draft.id) }
        }
        if !exchangesInFront.isEmpty {
            for atom in generation.atoms where atom.validToGeneration == nil && atom.draft.entities.contains(where: {
                $0.kind == ContextEntity.exchangeKind && exchangesInFront.contains($0.id)
            }) { suppressed.insert(atom.draft.id) }
        }
        var activation = learned
        for (source, weight) in sourceActivation {
            for atom in generation.atoms(sourceID: source) where atom.validToGeneration == nil {
                activation[atom.draft.id] = max(activation[atom.draft.id] ?? 0, weight)
            }
        }
        return (suppressed, activation)
    }
}
