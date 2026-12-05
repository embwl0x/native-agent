import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AfterTurnInterpretation.swift` | Saved interpretation, claims and evidence codec |

public struct AfterTurnInterpretation: Codable, Sendable {
    public let memories: [MemoryManagerDecision]
    public let affect: CognitiveSubstrate.AffectAppraisal
    public let caring: CaringAppraisalVerdict
    public let cares: [CognitiveCareJudgment]
    public let careFaults: [String]?
    public let promises: [MemoryManagerPromise]
    public let settled: [MemoryManagerSettlement]
    public let appAuthored: Bool
    public let model: String?
    public let surface: String
    public let redactedQuotes: Bool?

    package func quoteText(_ text: String) -> String {
        redactedQuotes == true ? TurnSecretRedactor.redactText(text) : text
    }

    public init(memories: [MemoryManagerDecision],
                affect: CognitiveSubstrate.AffectAppraisal, caring: CaringAppraisalVerdict,
                cares: [CognitiveCareJudgment] = [], careFaults: [String]? = nil, promises: [MemoryManagerPromise] = [],
                settled: [MemoryManagerSettlement] = [], appAuthored: Bool = false,
                model: String?, surface: String, redactedQuotes: Bool? = nil) {
        self.memories = memories
        self.affect = affect
        self.caring = caring
        self.cares = cares
        self.careFaults = careFaults
        self.promises = promises
        self.settled = settled
        self.appAuthored = appAuthored
        self.model = model
        self.surface = surface
        self.redactedQuotes = redactedQuotes
    }

    private enum CodingKeys: String, CodingKey {
        case memories, affect, caring, cares, careFaults, promises, settled, appAuthored, model, surface, redactedQuotes
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        memories = try values.decode([MemoryManagerDecision].self, forKey: .memories)
        affect = try values.decode(CognitiveSubstrate.AffectAppraisal.self, forKey: .affect)
        caring = try values.decode(CaringAppraisalVerdict.self, forKey: .caring)
        cares = try values.decode([CognitiveCareJudgment].self, forKey: .cares)
        careFaults = try values.decodeIfPresent([String].self, forKey: .careFaults)
        promises = try values.decode([MemoryManagerPromise].self, forKey: .promises)
        settled = try values.decode([MemoryManagerSettlement].self, forKey: .settled)
        appAuthored = try values.decode(Bool.self, forKey: .appAuthored)
        model = try values.decodeIfPresent(String.self, forKey: .model)
        surface = try values.decode(String.self, forKey: .surface)
        redactedQuotes = try values.decodeIfPresent(Bool.self, forKey: .redactedQuotes)
    }
}
