import Foundation
import PersistenceCore
// Blueprint: | `BotSettingsFields.swift` | Helper settings with the notebook limits used when saving |

struct BotSettingsFields: DoorObjectSchema {
    static let nameField = DoorFieldDescriptor.string("name", "Name chosen for this bot.", required: true)
    static let personalityField = DoorFieldDescriptor.string("personality", """
        Who this helper is: its own personality, voice and character, in your words. It is its own someone, never you. Omit for a helper \
        defined by its job alone.
        """)
    static let briefField = DoorFieldDescriptor.string("brief", "The helper's complete job, including any desired output form, in the agent's words.", required: true)
    static let providerField = DoorFieldDescriptor.string("provider", """
        Connected provider ID for a pinned model. bot.list include_models true shows accounts and model choices. Omit provider, model, \
        reasoning_effort and fast to follow Providers for Chat.
        """)
    static let modelField = DoorFieldDescriptor.string("model", """
        An explicit model choice pins this helper to that model. Supply its provider and supported reasoning_effort. Omit to follow \
        Providers for Chat.
        """)
    static let modelPinnedField = DoorFieldDescriptor("model_pinned", ToolSchema.boolSchema("""
        False follows Providers for Chat and clears the saved provider/model/Think/Fast choice. Conflicting per-helper settings in the same \
        call are refused; matching inherited values are accepted as no-ops with a note. True pins the supplied choice. Creation defaults to \
        following Providers unless model is explicitly supplied.
        """), required: false)
    static let reasoningEffortField = DoorFieldDescriptor.string("reasoning_effort", "Supported Think level for a pinned model. Followers use Providers for Chat's Think level.")
    static let fastField = DoorFieldDescriptor("fast", ToolSchema.boolSchema("Fast service tier; only for a pinned model — a helper that follows Providers uses Chat's"), required: false)
    static let scheduleField = DoorFieldDescriptor.string("schedule", """
        Timing: manual, every 30 minutes, every 4 hours for a week, daily at 09:00, weekdays at 09:00, or weekly on monday at 09:00. Use \
        24-hour HH:mm on this Mac's local clock; times follow the Mac when it changes zone. Intervals must meet Minimum cadence on the Bots \
        page (1–15 minutes; default 15). Supply schedule OR cadence, never both. Other prose is refused rather than guessed. Example: \
        \"every 30 minutes\".
        """)
    static let untilField = DoorFieldDescriptor.string("until", """
        End automatic starts after a duration (1 day, 2 weeks, 1 month) or at a future ISO 8601 instant. Omit for open-ended creation \
        or to keep the current end on edit. "until stopped" clears the end. Direct messages and Run once stay available.
        """)
    static let dailyTokenCeilingField = DoorFieldDescriptor("daily_token_ceiling",
        ToolSchema.intSchema("Daily allowance for starting runs. Each run reserves its token limit and adds any reported overage.", minimum: 1),
        required: false)
    static let notifyConditionField = DoorFieldDescriptor.string("notify_condition", """
        The Bots editor's Tell me if: after each scheduled, event or run-once run, the helper judges its own result against this condition \
        and the user is notified only when it is met. An empty string clears it.
        """)
    static let briefAgentWhenField = DoorFieldDescriptor.string("brief_agent_when", """
        When to brief you privately after scheduled or event work. Use "always" or a condition in your own words. A match, \
        uncertainty or failure comes straight to your thoughts. No review timer needed. An empty string clears it. Choose one audience, \
        clearing notify_condition in the same edit if switching from user alerts.
        """)
    static let notebookField = DoorFieldDescriptor.string("notebook", """
        A dated note of up to \(BotDefinition.noteBound) characters shown every run. Oldest whole notes drop past \
        \(BotDefinition.notebookBound) characters. An empty string clears the notebook. Only the agent writes here. \
        A helper at work uses bot.learn.
        """).nullable()
    static let budgetField = DoorFieldDescriptor.object("budget", BotBudgetFields.self)
    static let eventTriggerField = DoorFieldDescriptor.object("event_trigger", BotEventFields.self, description: """
                Wake the helper on an outside event, as On an event does in the Bots editor. The event replaces the schedule: the helper keeps no \
                timing of its own. Any later schedule or cadence change removes the trigger. Autonomy off holds an event instead of running it.
                """)

    static func cadenceField(_ minimumInterval: TimeInterval?) -> DoorFieldDescriptor {
        let interval = BotCadenceFields.intervalField(minimumInterval)
        return DoorFieldDescriptor("cadence", .object([
            "description": .string("""
                    Advanced timing object; prefer schedule for simple timing. Supply exactly one non-null manual, interval or cron branch, never \
                    alongside schedule. Interval seconds must meet Minimum cadence on the Bots page (60–900 seconds; default 900). cron requires \
                    expression, read on this Mac's local clock. Example: {\"manual\":{}}.
                    """),
            "type": .string("object"), "additionalProperties": .bool(false), "minProperties": .int(1), "maxProperties": .int(1),
            "properties": ToolSchema.obj([("manual", BotCadenceFields.manualField.schema),
                (interval.name, interval.schema), ("cron", BotCadenceFields.cronField.schema)])
        ]), required: false)
    }

    static func fields(name: DoorFieldDescriptor, brief: DoorFieldDescriptor, minimumInterval: TimeInterval?) -> NonEmptyFields {
        NonEmptyFields(name,
            personalityField.nullable(),
            brief,
            providerField.nullable(),
            modelField.nullable(),
            modelPinnedField.nullable(),
            reasoningEffortField.nullable(),
            fastField.nullable(),
            scheduleField.nullable(),
            untilField.nullable(),
            cadenceField(minimumInterval).nullable(),
            budgetField.nullable(),
            dailyTokenCeilingField.nullable(),
            eventTriggerField.nullable(),
            notifyConditionField.nullable(),
            briefAgentWhenField.nullable())
    }

    static func edits(minimumInterval: TimeInterval?) -> NonEmptyFields {
        fields(name: DoorFieldDescriptor(nameField.name, ToolSchema.nullable(nameField.schema), required: false),
               brief: DoorFieldDescriptor(briefField.name, ToolSchema.nullable(briefField.schema), required: false),
               minimumInterval: minimumInterval)
    }

    static let doorFields = edits(minimumInterval: nil)

    let name: String?
    let personality: String?
    let brief: String?
    let provider: String?
    let model: String?
    let modelPinned: Bool?
    let reasoningEffort: String?
    let fast: Bool?
    let schedule: String?
    let until: String?
    let cadence: BotCadenceFields?
    let budget: BotBudgetFields?
    let dailyTokenCeiling: Int?
    let eventTrigger: BotEventFields?
    let notifyCondition: String?
    let briefAgentWhen: String?
    let notebook: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        name = try door.string(door.declaredField(Self.nameField.name)).flatMap { $0.isEmpty ? nil : $0 }
        personality = try door.string(door.declaredField(Self.personalityField.name)).flatMap { $0.isEmpty ? nil : $0 }
        brief = try door.string(door.declaredField(Self.briefField.name)).flatMap { $0.isEmpty ? nil : $0 }
        provider = try door.string(door.declaredField(Self.providerField.name)).flatMap { $0.isEmpty ? nil : $0 }
        model = try door.string(door.declaredField(Self.modelField.name)).flatMap { $0.isEmpty ? nil : $0 }
        modelPinned = try door.bool(door.declaredField(Self.modelPinnedField.name))
        reasoningEffort = try door.string(door.declaredField(Self.reasoningEffortField.name)).flatMap { $0.isEmpty ? nil : $0 }
        fast = try door.bool(door.declaredField(Self.fastField.name))
        schedule = try door.string(door.declaredField(Self.scheduleField.name))
        until = try door.string(door.declaredField(Self.untilField.name))
        cadence = try door.object(door.declaredField("cadence"), as: BotCadenceFields.self)
        budget = try door.object(door.declaredField(Self.budgetField.name), as: BotBudgetFields.self)
        dailyTokenCeiling = try door.int(door.declaredField(Self.dailyTokenCeilingField.name))
        eventTrigger = try door.object(door.declaredField(Self.eventTriggerField.name), as: BotEventFields.self)
        notifyCondition = try door.string(door.declaredField(Self.notifyConditionField.name))
        briefAgentWhen = try door.string(door.declaredField(Self.briefAgentWhenField.name))
        if let field = try? door.declaredField(Self.notebookField.name) { notebook = try door.string(field) } else { notebook = nil }
    }

    var hasEdit: Bool { editsDefinition || notebook != nil }

    var editsDefinition: Bool {
        name != nil || personality != nil || brief != nil || provider != nil || model != nil || modelPinned != nil ||
            reasoningEffort != nil || fast != nil || schedule != nil || until != nil || cadence != nil || budget != nil ||
            dailyTokenCeiling != nil || eventTrigger != nil || notifyCondition != nil || briefAgentWhen != nil
    }

    var submittedModelSettings: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.providerField.name] = provider.map(JSONValue.string)
        fields[Self.modelField.name] = model.map(JSONValue.string)
        fields[Self.reasoningEffortField.name] = reasoningEffort.map(JSONValue.string)
        fields[Self.fastField.name] = fast.map(JSONValue.bool)
        return fields
    }
}
