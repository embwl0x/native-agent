import Foundation
import NativeAgentCore
import MindCore
import SenseCore
import DeskCore
import PersistenceCore
import ProviderRouting
import NativeAgentShared
// Blueprint: | `TurnContext.swift` | Prepared turn input, reach and agent-now cursor |


public struct TurnReach: Sendable, Equatable {
    public internal(set) var persona = ""
    public internal(set) var guidance = ""
    public internal(set) var expression: JSONValue = .null
    public internal(set) var pins: [String] = []
    public internal(set) var recall = ""
    public internal(set) var packet = ""
    public internal(set) var history = ""
    public internal(set) var facts: [String] = []
    public internal(set) var runtime: JSONValue = .null
    public internal(set) var body: JSONValue = .null
}

struct AgentNowCursor: Sendable {
    let at: Date?
    var text: String?

    func delivered(in input: String) -> AgentNowCursor {
        if let text, !text.isEmpty, !input.contains(text) { return AgentNowCursor(at: nil) }
        return AgentNowCursor(at: at)
    }
}

public struct TurnContext: Sendable {
    var answerObligation: Experience.Obligation?
    var privateWorkingMemory: String = ""
    var innerStream: [String] = []
    public let surface: String
    public let personaID: String?
    public let personaDocs: [String: String]
    public let personaFingerprint: String
    public let recalled: [MemoryRecallHit]
    var memoryRecallOutcome: MemoryRecallTraceOutcome?
    public internal(set) var modelId: String
    public internal(set) var reasoningEffort: String
    public let providerId: String?
    public let serviceTier: String?
    public let toolsAvailable: [String]
    public internal(set) var toolSchemas: [LLMToolSchema]
    public internal(set) var systemPrompt: String?
    public let userMessage: String
    public internal(set) var systemSegments: SystemPromptSegments?
    public let imageBlocks: [LLMContentBlock]
    public let fluidContextTurn: ContextPreparedTurn?
    public internal(set) var historyMessages: [LLMMessage]
    public internal(set) var turnVolatileBlock: String?
    package var historyReplaySpec: SessionReplaySpec? = nil
    package var historyIdentities: Set<String> = []
    package var historyContextWindow = "0:"
    public var preparationMs: Int64?
    public internal(set) var usageCreditMemoryIDs: [String] = []
    var partsDelivery: (@Sendable (String) -> Void)? = nil
    var bodyFelt: BodyFelt.Pending? = nil
    var userEye: UserEye.Pending? = nil
    var agentNow: AgentNowCursor? = nil
    var recentActsRead: AgentNowCursor? = nil
    var recentLifeActs: Set<String> = []
    var lifeShown: [JSONValue] = []
    var partsInMind: AppActions.PartsInMind = ([], [])
    var activeDeskWork: [String] = []
    var cognitiveRuntimeContext: String? = nil
    var cognitiveFeelingFrame: CognitiveFeelingFrame?
    public internal(set) var turnReach: TurnReach
    public var resolvedRecalledIds: [String] {
        var out: [String] = []
        var seen = Set<String>()
        for hit in recalled {
            if case .object(let obj)? = hit.extras,
               case .string(let id)? = obj["id"],
               seen.insert(id).inserted {
                out.append(id)
            }
        }
        for id in fluidContextTurn?.selectedMemoryRecordIDs ?? [] where seen.insert(id).inserted {
            out.append(id)
        }
        return Array(out.prefix(32))
    }

    public init(
        surface: String,
        personaID: String? = nil,
        personaDocs: [String: String],
        personaFingerprint: String,
        recalled: [MemoryRecallHit],
        modelId: String,
        reasoningEffort: String,
        providerId: String? = nil,
        serviceTier: String? = nil,
        toolsAvailable: [String],
        userMessage: String,
        toolSchemas: [LLMToolSchema] = [],
        imageBlocks: [LLMContentBlock] = [],
        fluidContextTurn: ContextPreparedTurn? = nil,
        historyMessages: [LLMMessage] = [],
        turnVolatileBlock: String? = nil,
        preparationMs: Int64? = nil,
        turnReach: TurnReach
    ) {
        self.surface = surface
        self.personaID = personaID
        self.personaDocs = personaDocs
        self.personaFingerprint = personaFingerprint
        self.recalled = recalled
        self.modelId = modelId
        self.reasoningEffort = reasoningEffort
        self.providerId = providerId
        self.serviceTier = serviceTier
        self.toolsAvailable = toolsAvailable
        self.toolSchemas = toolSchemas
        self.userMessage = userMessage
        self.imageBlocks = imageBlocks
        self.fluidContextTurn = fluidContextTurn
        self.historyMessages = historyMessages
        self.turnVolatileBlock = turnVolatileBlock
        self.preparationMs = preparationMs
        self.turnReach = turnReach
    }

    func composing(_ system: SystemPromptSegments, tools: [String]?) -> TurnContext {
        var copy = self
        copy.systemSegments = system
        copy.systemPrompt = system.combined
        if let tools { copy.toolSchemas = toolSchemas.filter { tools.contains($0.name) } }
        return copy
    }

    public func splittingVolatileBlock(appending trailingSection: String = "") -> TurnContext {
        let volatileBlock = (innerStream + (systemSegments.map { [$0.dynamic, trailingSection] } ?? []))
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        guard !volatileBlock.isEmpty else { return self }
        var copy = self
        if let segments = systemSegments {
            let lifted = SystemPromptSegments(stable: segments.stable, dynamic: "")
            copy.systemPrompt = lifted.combined
            copy.systemSegments = lifted
        }
        copy.turnVolatileBlock = volatileBlock
        return copy
    }
}
