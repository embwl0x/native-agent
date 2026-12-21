import MacNerves
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `ToolDispatcher+BotContracts.swift` | Helper admission, reporting audience and assignment timing |

extension ToolDispatcher {
    static func standingBotApprovalReason(input: BotDeleteArgs, dataRoot: URL) -> String {
        let definitions = BotDefinitionStore(dataRoot: dataRoot)
        guard let id = try? botReference(input.id, definitions: definitions, dataRoot: dataRoot),
              let bot = try? definitions.get(id) else { return "Delete this bot? Its saved notes stay." }
        return "Delete the bot \(bot.name)? Its saved notes stay."
    }

    static let standingBotReaderID = "agent"

    func standingBotsArgumentRefusal(_ context: ActionContext, input: StandingBotCall) async -> JSONValue? {
        let tool = context.tool
        guard ["bot_create", "bot_update", "bot_learn"].contains(tool) else { return nil }
        let definitions = BotDefinitionStore(dataRoot: dataRoot)
        do {
            switch input {
            case .create(let args):
                let candidate = try await botCreateCandidate(args)
                try botCheck(candidate.bot, definitions: definitions, schedule: args.settings.schedule)
            case .update(let args):
                _ = try botNotebookEdit(args.settings, turn: context.turn, surface: context.surface)
                let candidate = try await botUpdateCandidate(args, definitions: definitions)
                do { try botCheck(candidate.bot, definitions: definitions, schedule: args.settings.schedule) }
                catch let error as ToolFailureError { throw botFieldsError(error) }
            case .learn(let args):
                _ = try botLearning(args, turn: context.turn, surface: context.surface)
            default: return nil
            }
            return nil
        } catch let error as BotChatContract.FollowingSettingsRefusal {
            return botFollowingRefusal(error, tool: tool, code: "invalid_arguments")
        } catch {
            var result = ChatToolOutcome.failure(error: error, tool: tool)
            if case .object(var fields) = result {
                let code = (error as? ToolFailureError)?.code ?? "invalid_arguments"
                fields["reason"] = .string(code)
                fields["failure_code"] = .string(code)
                fields["detail"] = .string(ChatToolOutcome.errorMessage(error))
                fields["effects"] = .string("none")
                result = ChatToolOutcome.normalizedFailure(.object(fields), tool: tool)
            }
            return result
        }
    }

    func botCreateCandidate(_ args: BotCreateArgs) async throws -> (bot: BotDefinition, notes: [String]) {
        let settings = args.settings
        var bot = BotDefinition(name: try botString(settings.name, field: "name"),
                                brief: try botString(settings.brief, field: "brief"),
                                cadence: .manual,
                                budget: settings.budget?.value
                                    ?? BotBudget(tokens: BotRunLimits.maximumTokens))
        bot.personality = try settings.personality.map { try botString($0, field: "personality") }
        bot.provider = try settings.provider.map { try botString($0, field: "provider") }
        bot.model = try settings.model.map { try botString($0, field: "model") }
        bot.reasoningEffort = try settings.reasoningEffort.map { try botString($0, field: "reasoning_effort") }
        bot.fast = settings.fast
        bot.modelPinned = settings.modelPinned ?? (bot.model != nil)
        let notes = try await BotChatContract.followingSettings(for: bot, fields: settings.submittedModelSettings, dataRoot: dataRoot)
        if bot.modelPinned != true { bot.followProviders() }
        try await botRouteCheck(bot)
        bot.paused = args.paused ?? false
        bot.dailyTokenCeiling = settings.dailyTokenCeiling
        try setBotTiming(settings, on: &bot)
        try botDelivery(settings, to: &bot)
        return (bot, notes)
    }

    func botUpdateCandidate(_ args: BotUpdateArgs, definitions: BotDefinitionStore) async throws -> (
        bot: BotDefinition, notes: [String]) {
        let edits = args.settings
        guard edits.hasEdit else { throw botArgumentError("fields must contain at least one setting", field: "fields",
            accepted: "An object containing at least one setting to change.") }
        var bot = try definitions.get(botReference(args.id, definitions: definitions, dataRoot: dataRoot))
        let saved = bot
        let notes: [String]
        do {
            if let value = edits.name { bot.name = try botString(value, field: "name") }
            if let value = edits.brief { bot.brief = try botString(value, field: "brief") }
            if let value = edits.personality { bot.personality = try botString(value, field: "personality") }
            try setBotTiming(edits, on: &bot)
            try botDelivery(edits, to: &bot)
            if let value = edits.provider { bot.provider = try botString(value, field: "provider") }
            if let value = edits.model { bot.model = try botString(value, field: "model"); bot.modelPinned = true }
            if let value = edits.modelPinned { bot.modelPinned = value }
            if let value = edits.reasoningEffort { bot.reasoningEffort = try botString(value, field: "reasoning_effort") }
            if let value = edits.fast { bot.fast = value }
            if let value = edits.dailyTokenCeiling { bot.dailyTokenCeiling = value }
            if let value = edits.budget { bot.budget = value.value }
            notes = try await BotChatContract.followingSettings(for: bot, fields: edits.submittedModelSettings, dataRoot: dataRoot)
            if bot.modelPinned != true { bot.followProviders() }
            try await botRouteCheck(bot, held: saved.modelPinned == true && saved.provider == bot.provider ? saved.model : nil)
        } catch let error as ToolFailureError {
            throw botFieldsError(error)
        }
        return (bot, notes)
    }

    private func botDelivery(_ settings: BotSettingsFields, to bot: inout BotDefinition) throws {
        if let value = settings.notifyCondition {
            bot.notificationCondition = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        }
        if let value = settings.briefAgentWhen {
            bot.briefAgentWhen = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        }
        guard bot.briefAgentWhen == nil || bot.notificationCondition == nil else {
            throw botArgumentError("Choose one recipient for this helper's condition.", field: "brief_agent_when",
                accepted: "brief_agent_when for you or notify_condition for the user. Clear the old condition with an empty string in this edit.")
        }
    }

    private func botRouteCheck(_ bot: BotDefinition, held: String? = nil) async throws {
        let accepted = """
            Follow Providers with model_pinned false, or pin a connected provider/model/reasoning_effort choice from bot_list \
            include_models true.
            """
        if bot.modelPinned == true, let provider = bot.provider, let model = bot.model,
           let refusal = try await ProviderRouter(dataRoot: dataRoot).botModelRefusal(provider: provider, model: model, held: held) {
            throw ToolFailureError(refusal.message, argumentPath: refusal.field.map { "$." + $0 }, accepted: accepted, effects: .none,
                                   code: refusal.code)
        }
        do { _ = try await BotChatContract.choice(for: bot, dataRoot: dataRoot) }
        catch { throw ToolFailureError(String(describing: error), argumentPath: "$", accepted: accepted, effects: .none) }
    }
}

func botArgumentError(_ message: String, field: String, accepted: String) -> ToolFailureError {
    ToolFailureError(message, argumentPath: "$." + field, accepted: accepted, effects: .none)
}

func botFollowingRefusal(_ error: BotChatContract.FollowingSettingsRefusal, tool: String, code: String) -> JSONValue {
    let prefix = tool == "bot_update" ? "$.fields." : "$."
    let problems: [JSONValue] = error.problems.map {
        .object(["argument_path": .string(prefix + $0.field), "detail": .string($0.message)])
    }
    return ChatToolOutcome.normalizedFailure(.object([
        "status": .string("refused"), "reason": .string(code), "failure_code": .string(code),
        "effects": .string("none"), "detail": .string(error.localizedDescription),
        "argument_path": error.problems.first.map { .string(prefix + $0.field) } ?? .null,
        "argument_errors": .array(problems),
        "accepted": .string("""
            Omit per-helper settings to follow Providers, submit the inherited value as a no-op, or pin a model (model_pinned:true, model, \
            provider) to set them.
            """)
    ]), tool: tool)
}

func botFieldsError(_ error: ToolFailureError) -> ToolFailureError {
    ToolFailureError(error.message, argumentPath: error.argumentPath.map { "$.fields" + $0.dropFirst() },
        accepted: error.accepted, effects: error.effects, owner: error.owner, nextCall: error.nextCall, tap: error.tap,
        personDecides: error.personDecides, code: error.code, status: error.status, instruction: error.instruction, recovery: error.recovery)
}

func recordBotCadenceShim(_ settings: BotSettingsFields) {
    if settings.cadence?.omittedNullBranches.isEmpty == false {
        TurnTraceBus.fireFromContext(kind: "shim.fired", payload: .object(["id": .string("T21"),
            "site": .string("ToolDispatcher+BotContracts.swift:recordBotCadenceShim")]), turn: nil)
    }
}

func botTimingError(_ error: ToolFailureError, schedule: String?) -> ToolFailureError {
    if schedule != nil, error.argumentPath?.hasPrefix("$.cadence") == true {
        return botArgumentError(error.message, field: "schedule",
            accepted: "A schedule string: every N minutes or every N hours, with positive integer N and an interval meeting the reported minimum.")
    }
    return error
}

func botCheck(_ candidate: BotDefinition, definitions: BotDefinitionStore, schedule: String?) throws {
    do { try definitions.check(candidate) }
    catch let error as ToolFailureError {
        throw botTimingError(error, schedule: schedule)
    }
}

func botString(_ value: String?, field: String) throws -> String {
    guard let text = value else { throw botArgumentError("missing " + field, field: field, accepted: "A string.") }
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw botArgumentError("empty " + field, field: field,
        accepted: "A nonblank string.") }
    return text
}

func botID(_ value: String?) throws -> UUID {
    guard let id = UUID(uuidString: try botString(value, field: "id")) else { throw StandingBotsError.invalidValue("id must be a UUID") }
    return id
}

enum BotCorrespondent {
    case helper(UUID)
    case contact(String)
}

func botCorrespondent(_ reference: String?, definitions: BotDefinitionStore, dataRoot: URL) throws -> BotCorrespondent {
    let text = try botString(reference, field: "id").trimmingCharacters(in: .whitespacesAndNewlines)
    let id = UUID(uuidString: text.hasPrefix("bot:") ? String(text.dropFirst(4)) : text) ?? BotDefinition.id(forSession: text)
    if let id {
        do { _ = try definitions.get(id); return .helper(id) }
        catch StandingBotsError.notFound { }
    }
    let matches: [BotDefinition] = if id == nil {
        try definitions.list().filter { $0.name.caseInsensitiveCompare(text) == .orderedSame }
    } else { [] }
    if matches.count == 1, let helper = matches.first { return .helper(helper.id) }
    if matches.isEmpty {
        let contacts = try AgentPeerStore(dataRoot: dataRoot).references(named: text)
        if contacts.count == 1, let contact = contacts.first { return .contact(contact) }
        if contacts.count > 1 {
            throw ToolFailureError("More than one agent contact matches \(text). Choose its exact address from agent.contacts. Nothing ran.",
                argumentPath: "$.id", effects: .none,
                nextCall: ToolFailureError.call("app", ["action": .string("agent.contacts")]), recovery: .inspect)
        }
    }
    throw botArgumentError(matches.isEmpty ? "No helper matches \(text). Use an id from bot.list."
        : "More than one helper has that name; use its UUID from bot.list.",
        field: "id", accepted: "A helper UUID or exact name from bot.list.")
}

func botReference(_ reference: String?, definitions: BotDefinitionStore, dataRoot: URL, question: String? = nil) throws -> UUID {
    switch try botCorrespondent(reference, definitions: definitions, dataRoot: dataRoot) {
    case .helper(let id): return id
    case .contact(let contact):
        let text = (reference ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let action: String
        let guidance: String
        let recovery: ToolFailureError.Recovery
        var contactArgs: [String: JSONValue] = ["agent": .string(contact)]
        if let question {
            action = "agent.message"
            contactArgs["text"] = .string(question)
            guidance = "Use agent.message to ask it."
            recovery = .correctArguments
        } else {
            action = "agent.read"
            guidance = "Read its conversation with agent.read."
            recovery = .inspect
        }
        throw ToolFailureError("\(text) is an agent contact, not a helper. \(guidance) Nothing ran.",
            argumentPath: "$.id", accepted: "A helper UUID or exact name from bot.list.", effects: .none,
            nextCall: ToolFailureError.call("app", ["action": .string(action), "args": .object(contactArgs)]),
            recovery: recovery)
    }
}

private func botEventTrigger(_ trigger: BotEventFields) throws -> BotEventTrigger {
    let raw = try botString(trigger.source, field: "event_trigger.source")
    guard let source = BotEventSource(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else {
        throw botArgumentError("event_trigger.source must be slack", field: "event_trigger.source", accepted: "slack.")
    }
    let filter = try botString(trigger.filter, field: "event_trigger.filter").trimmingCharacters(in: .whitespacesAndNewlines)
    if !BotEventTrigger.isChannelID(filter) {
        throw botArgumentError("""
            A Slack trigger needs the channel ID, such as C0123ABCD, not its name. In Slack, open the channel, choose View channel details, and \
            copy the ID at the bottom.
            """, field: "event_trigger.filter", accepted: "A Slack channel ID such as C0123ABCD.")
    }
    let keyword = trigger.keyword
    return BotEventTrigger(source: source, filter: filter.uppercased(), keyword: keyword)
}

private var botTriggerTimingError: ToolFailureError { botArgumentError(
    "An event-woken helper keeps no schedule: the event is what runs it. Drop schedule and cadence, or use schedule manual.",
    field: "event_trigger", accepted: "event_trigger with no schedule, or with schedule manual.") }

private func setBotTiming(_ args: BotSettingsFields, on bot: inout BotDefinition) throws {
    var timing = args.cadence?.value
    var until = args.until
    if var schedule = args.schedule {
        guard timing == nil else {
            throw botArgumentError("Choose one timing form.", field: "schedule", accepted: "Supply schedule or cadence.")
        }
        if let split = schedule.range(of: " for ", options: .caseInsensitive)
            ?? schedule.range(of: " until ", options: .caseInsensitive) {
            guard until == nil else {
                throw botArgumentError("Two end times supplied.", field: "until", accepted: "Set the end in schedule or until.")
            }
            let end = try botString(String(schedule[split.upperBound...]), field: "schedule")
            until = end.lowercased() == "stopped" && schedule[split].lowercased() == " until " ? "until stopped" : end
            schedule = String(schedule[..<split.lowerBound])
        }
        do { timing = try StandingBotSchedule.parse(botString(schedule, field: "schedule")) }
        catch StandingBotsError.invalidValue(let message) {
            throw botArgumentError(message, field: "schedule", accepted: "manual, every 4 hours for a week, daily at 09:00 or cadence")
        }
    }
    if let timing { bot.cadence = timing; bot.eventTrigger = nil }
    if let value = args.eventTrigger {
        guard timing == nil || timing == .manual else { throw botTriggerTimingError }
        bot.eventTrigger = try botEventTrigger(value)
        bot.cadence = .manual
    }
    if let until {
        do { bot.automaticUntil = try StandingBotSchedule.end(until) }
        catch StandingBotsError.invalidValue(let message) {
            throw botArgumentError(message, field: "until", accepted: "1 day, a week, 1 month, an ISO 8601 instant or until stopped")
        }
        if bot.automaticUntil != nil, !bot.hasAutomaticWork {
            throw botArgumentError("An on-demand helper has no automatic starts to end.", field: "until",
                accepted: "Give it a schedule or event trigger, or omit until.")
        }
    }
    if !bot.hasAutomaticWork { bot.automaticUntil = nil }
}

func botJSON<T: Encodable>(_ value: T) throws -> JSONValue {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    return try JSONDecoder().decode(JSONValue.self, from: encoder.encode(value))
}
