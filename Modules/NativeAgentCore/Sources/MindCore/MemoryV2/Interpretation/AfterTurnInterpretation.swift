import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AfterTurnInterpretation.swift` | Saved after-turn judgments, recall use and the difference between an owed section and one dropped after correction |

public struct AfterTurnInterpretation: Codable, Sendable {
    public package(set) var memories: [MemoryManagerDecision]?
    public package(set) var affect: CognitiveSubstrate.AffectAppraisal?
    public package(set) var caring: CaringAppraisalVerdict?
    public package(set) var cares: [CognitiveCareJudgment]?
    public package(set) var careFaults: [String]?
    public package(set) var promises: [MemoryManagerPromise]?
    package var manners: [MemoryManagerPromise.Manner]?
    public package(set) var settled: [MemoryManagerSettlement]?
    public package(set) var recalled: RecalledUse?
    public let appAuthored: Bool
    public package(set) var model: String?
    public package(set) var surface: String
    public let redactedQuotes: Bool?
    public private(set) var rejections: [AfterTurnPart: String]?

    package private(set) var dropped: Set<AfterTurnPart>?

    package mutating func finishCorrection(_ request: MemoryManagerRequest) {
        guard !request.judgmentRejections.isEmpty else { return }
        for part in AfterTurnPart.judged where request.judges(part) {
            guard let complaint = rejections?.removeValue(forKey: part) else { continue }
            dropped = (dropped ?? []).union([part])
            careFaults = (careFaults ?? []) + ["\(part.rawValue) was left out after correction: \(complaint)"]
        }
        if rejections?.isEmpty == true { rejections = nil }
    }

    package func accepted(_ part: AfterTurnPart) -> Bool {
        guard dropped?.contains(part) != true else { return false }
        return part == .leaned ? recalled != nil || rejections?.isEmpty != false : rejections?[part] == nil
    }

    package mutating func reject(_ part: AfterTurnPart, detail: String) {
        rejections = (rejections ?? [:]).merging([part: detail]) { _, newest in newest }
        switch part {
        case .memories: memories = nil
        case .affect: affect = nil
        case .caring: caring = nil
        case .cares: cares = nil
        case .promises:
            promises = nil
            manners = nil
        case .settled: settled = nil
        case .leaned: recalled = nil
        }
    }

    package func validCareShares(turn: CognitiveMomentTurn?) -> Bool {
        let reply = quoteText(turn?.assistant.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        return cares?.allSatisfy { care in
            guard let share = care.shared else { return true }
            return (turn?.attribution.map { $0.speaker == .owner } ?? (turn?.originPrincipal == "person")) && turn?.repliedAt == share.at
                && care.moved != 0 && MemoryManagerPromise.quoted(share.source, in: reply)
        } == true
    }

    package func adding(_ judgment: Self) -> Self {
        var combined = self
        guard var owed = rejections else { return self }
        for part in AfterTurnPart.allCases where owed[part] != nil {
            owed[part] = judgment.rejections?[part]
            if judgment.dropped?.contains(part) == true { combined.dropped = (combined.dropped ?? []).union([part]) }
            guard judgment.accepted(part) else { continue }
            switch part {
            case .memories: combined.memories = judgment.memories
            case .affect: combined.affect = judgment.affect
            case .caring:
                combined.caring = judgment.caring
                combined.model = judgment.model
                combined.surface = judgment.surface
            case .cares: combined.cares = judgment.cares
            case .promises:
                combined.promises = judgment.promises
                combined.manners = judgment.manners
            case .settled: combined.settled = judgment.settled
            case .leaned: break
            }
        }
        combined.recalled = recalled ?? judgment.recalled
        combined.rejections = owed.isEmpty ? nil : owed
        let faults = (careFaults ?? []) + (judgment.careFaults ?? []).filter { !(careFaults ?? []).contains($0) }
        combined.careFaults = faults.isEmpty ? nil : faults
        return combined
    }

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
        case memories, affect, caring, cares, careFaults, promises, manners, settled, recalled, appAuthored, model, surface, redactedQuotes, rejections, dropped
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let rejected = try values.decodeIfPresent([AfterTurnPart: String].self, forKey: .rejections)
        let omitted = try values.decodeIfPresent(Set<AfterTurnPart>.self, forKey: .dropped)
        if let omitted, omitted.contains(.leaned) || omitted.contains(where: { rejected?[$0] != nil }) {
            throw DecodingError.dataCorruptedError(forKey: .dropped, in: values, debugDescription: "Invalid dropped judgment parts.")
        }
        dropped = omitted
        func part<T: Decodable>(_ type: T.Type, _ part: AfterTurnPart, _ key: CodingKeys) throws -> T? {
            if rejected?[part] != nil || omitted?.contains(part) == true { return nil }
            return try values.decode(type, forKey: key)
        }
        memories = try part([MemoryManagerDecision].self, .memories, .memories)
        affect = try part(CognitiveSubstrate.AffectAppraisal.self, .affect, .affect)
        caring = try part(CaringAppraisalVerdict.self, .caring, .caring)
        cares = try part([CognitiveCareJudgment].self, .cares, .cares)
        careFaults = try values.decodeIfPresent([String].self, forKey: .careFaults)
        promises = try part([MemoryManagerPromise].self, .promises, .promises)
        manners = try rejected?[.promises] == nil ? values.decodeIfPresent([MemoryManagerPromise.Manner].self, forKey: .manners) : nil
        settled = try part([MemoryManagerSettlement].self, .settled, .settled)
        recalled = try values.decodeIfPresent(RecalledUse.self, forKey: .recalled)
        appAuthored = try values.decode(Bool.self, forKey: .appAuthored)
        model = try values.decodeIfPresent(String.self, forKey: .model)
        surface = try values.decode(String.self, forKey: .surface)
        redactedQuotes = try values.decodeIfPresent(Bool.self, forKey: .redactedQuotes)
        rejections = rejected?.isEmpty == false ? rejected : nil
    }
}
