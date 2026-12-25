import Foundation
import PersistenceCore
// Blueprint: | `BotEntry.swift` | The helper every helper action answers and takes: its job, timing, model, standing and checks; the list around it and the model choices |

struct BotEntry: DoorThing {
    static let kind = "helper"

    struct Event: Codable, Sendable {
        let source: String
        let filter: String
        let keyword: String?
    }

    struct Budget: Codable, Sendable {
        let tokens: Int
    }

    struct Checks: Codable, Sendable {
        let total: Int
        let completed: Int
        let lastStatus: String?
        let lastHealth: String?
        let lastCoverage: String?
        let coverage: ShelfCoverage?
        let lastCompleteCoverageAt: String?
        let completedWithIncompleteCoverage: Int?
        let underEarlierBriefs: Int?
    }

    struct Note: Codable, Sendable {
        let at: String
        let text: String
        let run: String?
        let conversation: String?
    }

    let id: String
    let name: String
    let schedule: String
    let schedulerStatus: String
    var standing: String? = nil
    let paused: Bool
    let canPause: Bool
    let modelSelection: String
    let brief: String
    var lastRunAt: String? = nil
    var lastReplyAt: String? = nil
    var checks: Checks? = nil
    let sessionID: String
    let personality: String?
    let until: String?
    let macTimezone: String?
    let eventTrigger: Event?
    let provider: String?
    let model: String?
    let modelPinned: Bool?
    let reasoningEffort: String?
    let fast: Bool?
    let budget: Budget
    let dailyTokenCeiling: Int?
    let notifyCondition: String?
    let briefAgentWhen: String?
    let briefVersion: Int?
    let createdAt: String?
    let updatedAt: String?
    let deleted: Bool?
    var notebook: [Note]? = nil
    let detail: String?
    let notes: [String]?

    init(_ bot: BotDefinition, details: Bool, currentModel: String?, detail: String? = nil, notes: [String] = []) {
        id = bot.id.uuidString
        name = bot.name
        schedule = StandingBotSchedule.describe(bot.cadence)
        let active = bot.eventTrigger != nil ? "on_event" : bot.cadence == .manual ? "manual" : "scheduled"
        schedulerStatus = bot.scheduleEnded ? "ended" : bot.paused ? "paused" : active
        paused = bot.paused
        canPause = bot.canPause
        modelSelection = bot.modelSelection(currentModel: currentModel)
        brief = bot.brief
        sessionID = bot.sessionID
        personality = bot.personality
        until = bot.automaticUntil.map { NativeTimestampFormat.plainZulu($0) }
        macTimezone = if case .cron = bot.cadence { TimeZone.current.identifier } else { nil }
        eventTrigger = bot.eventTrigger.map { .init(source: $0.source.rawValue, filter: $0.filter, keyword: $0.keyword) }
        provider = bot.provider
        model = bot.model
        modelPinned = bot.modelPinned
        reasoningEffort = bot.reasoningEffort
        fast = bot.fast
        budget = .init(tokens: bot.budget.tokens)
        dailyTokenCeiling = bot.dailyTokenCeiling
        notifyCondition = bot.notificationCondition
        briefAgentWhen = bot.briefAgentWhen
        briefVersion = details ? bot.briefVersion : nil
        createdAt = details ? NativeTimestampFormat.plainZulu(bot.createdAt) : nil
        updatedAt = details ? NativeTimestampFormat.plainZulu(bot.updatedAt) : nil
        deleted = details ? bot.deleted : nil
        self.detail = detail
        self.notes = notes.isEmpty ? nil : notes
    }

    mutating func stand(_ standing: HelperStanding) {
        let partial = standing.partialChecks
        let last = standing.lastCheck
        self.standing = standing.line
        lastRunAt = last.map { NativeTimestampFormat.plainZulu($0.runAt) }
        lastReplyAt = standing.lastReply.map { NativeTimestampFormat.plainZulu($0.runAt) }
        checks = .init(total: standing.checks, completed: standing.completedChecks,
            lastStatus: last?.runtimeStatus.wire, lastHealth: last?.runHealth.rawValue,
            lastCoverage: last.map { check in check.coverageComplete.map { $0 ? "complete" : "partial" } ?? "unreported" },
            coverage: last?.coverage, lastCompleteCoverageAt: standing.lastCovered.map { NativeTimestampFormat.plainZulu($0.runAt) },
            completedWithIncompleteCoverage: partial > 0 ? partial : nil,
            underEarlierBriefs: standing.earlierRuns > 0 ? standing.earlierRuns : nil)
    }

    mutating func open(_ notes: [BotNote]) {
        notebook = notes.map { .init(at: NativeTimestampFormat.plainZulu($0.at), text: $0.text, run: $0.run, conversation: $0.conversation) }
    }
}

struct BotList: DoorAnswer {
    let bots: [BotEntry]
    let unreadable: [String]?
    let unreadableNote: String?
    let modelChoices: [BotModelChoice]?
}

struct BotModelChoice: Codable, Sendable {
    struct Model: Codable, Sendable {
        let id: String
        let name: String?
        let supportedReasoningEfforts: [String]?
        let defaultReasoningEffort: String?
        let supportsFast: Bool?
        let supportsTools: Bool?
        let controlsNote: String?
    }

    let provider: String
    let name: String
    let readiness: String?
    let catalogSource: String?
    let models: [Model]
    let modelsTruncated: Bool?
    let modelsNote: String?
    let modelsFetched: String?

    init?(_ value: JSONValue) {
        guard let row = value.objectValue, let provider = row["provider"]?.stringValue else { return nil }
        self.provider = provider
        name = row["name"]?.stringValue ?? provider
        readiness = row["readiness"]?.stringValue
        catalogSource = row["catalog_source"]?.stringValue
        models = (row["models"]?.arrayValue ?? []).compactMap { entry in
            guard let model = entry.objectValue, let id = model["id"]?.stringValue else { return nil }
            return Model(id: id, name: model["name"]?.stringValue,
                supportedReasoningEfforts: model["supported_reasoning_efforts"]?.arrayValue?.compactMap(\.stringValue),
                defaultReasoningEffort: model["default_reasoning_effort"]?.stringValue, supportsFast: model["supports_fast"]?.boolValue,
                supportsTools: model["supports_tools"]?.boolValue, controlsNote: model["controls_note"]?.stringValue)
        }
        modelsTruncated = row["models_truncated"]?.boolValue
        modelsNote = row["models_note"]?.stringValue
        modelsFetched = row["models_fetched"]?.stringValue
    }
}

struct BotLearned: DoorAnswer {
    let detail: String
    let noteCount: Int
}
