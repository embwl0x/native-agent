import Foundation
// Blueprint: | `BotDefinition.swift` | Helper identity, cadence, automatic lifetime and on-demand availability |

public struct BotBudget: Codable, Equatable, Sendable {
    public var tokens: Int
    public init(tokens: Int) {
        self.tokens = tokens
    }
}

public struct BotDefinition: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public var personality: String? = nil
    public var brief: String
    public internal(set) var briefVersion: Int
    public var cadence: BotCadence
    public var automaticUntil: Date?
    public var eventTrigger: BotEventTrigger? = nil
    public var provider: String? = nil
    public var model: String? = nil
    public var modelPinned: Bool? = false
    public var reasoningEffort: String? = nil
    public var fast: Bool? = nil
    public var dailyTokenCeiling: Int? = nil
    public var notificationCondition: String? = nil
    public var briefAgentWhen: String? = nil
    public var deleted: Bool? = nil
    public internal(set) var notebook: [BotNote]? = nil
    public var sessionID: String { Self.sessionID(for: id) }
    public static func sessionID(for id: UUID) -> String { "bot-" + id.uuidString.lowercased() }

    public static func id(forSession sessionID: String?) -> UUID? {
        guard let sessionID, sessionID.hasPrefix("bot-") else { return nil }
        return UUID(uuidString: String(sessionID.dropFirst(4)))
    }
    public var budget: BotBudget
    public var paused: Bool
    var hasAutomaticWork: Bool { cadence != .manual || eventTrigger != nil }
    var scheduleEnded: Bool { automaticUntil.map { Date() >= $0 } ?? false }
    var canPause: Bool { hasAutomaticWork && !scheduleEnded }
    var scheduleWords: String {
        if scheduleEnded { return "On demand" }
        let cadence = eventTrigger.map { "On " + $0.label } ?? StandingBotSchedule.words(self.cadence)
        return cadence + (automaticUntil.map { " until " + BotsShelfRecord.shortDate($0) } ?? "")
    }
    var automaticHold: String? {
        if !hasAutomaticWork { return "This helper is available on demand." }
        if scheduleEnded { return "Automatic runs ended. Set a new until with bot.update to extend them." }
        return paused ? "The helper is paused" : nil
    }
    public let createdAt: Date
    public internal(set) var updatedAt: Date

    public init(id: UUID = UUID(), name: String, brief: String, cadence: BotCadence,
                budget: BotBudget, paused: Bool = false,
                createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.brief = brief
        self.briefVersion = 1
        self.cadence = cadence
        self.budget = budget
        self.paused = paused
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }
}

extension BotDefinition {
    private enum CodingKeys: String, CodingKey {
        case id, name, personality, brief, briefVersion, cadence, automaticUntil, budget, paused, createdAt, updatedAt
        case provider, model, modelPinned, reasoningEffort, fast, dailyTokenCeiling, notificationCondition, briefAgentWhen, deleted
        case eventTrigger, notebook
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        personality = try c.decodeIfPresent(String.self, forKey: .personality)
        brief = try c.decode(String.self, forKey: .brief)
        briefVersion = try c.decode(Int.self, forKey: .briefVersion)
        cadence = try c.decode(BotCadence.self, forKey: .cadence)
        automaticUntil = try c.decodeIfPresent(Date.self, forKey: .automaticUntil)
        budget = try c.decode(BotBudget.self, forKey: .budget)
        paused = try c.decode(Bool.self, forKey: .paused)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        provider = try c.decodeIfPresent(String.self, forKey: .provider)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        modelPinned = try c.decodeIfPresent(Bool.self, forKey: .modelPinned)
        reasoningEffort = try c.decodeIfPresent(String.self, forKey: .reasoningEffort)
        fast = try c.decodeIfPresent(Bool.self, forKey: .fast)
        dailyTokenCeiling = try c.decodeIfPresent(Int.self, forKey: .dailyTokenCeiling)
        notificationCondition = try c.decodeIfPresent(String.self, forKey: .notificationCondition)
        briefAgentWhen = try c.decodeIfPresent(String.self, forKey: .briefAgentWhen)
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted)
        eventTrigger = try c.decodeIfPresent(BotEventTrigger.self, forKey: .eventTrigger)
        notebook = try c.decodeIfPresent([BotNote].self, forKey: .notebook)
    }

}
