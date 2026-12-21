import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ConnectorActionDescriptor.swift` | `ConnectorActionDescriptor`, `connectorActionDescriptors`; Static schemas. |




public struct ConnectorActionDescriptor: Codable, Sendable, Equatable {
    public var id: String
    public var connectorId: String
    public var connector: String?
    public var name: String?
    public var description: String?
    public var userTitle: String
    public var userLine: String
    public var risk: String
    public var dryRunAvailable: Bool
    public var requiresApproval: Bool
    public var category: String?
    public var inputSchema: JSONValue?

    public init(
        id: String,
        connectorId: String,
        connector: String? = nil,
        name: String? = nil,
        description: String? = nil,
        userTitle: String,
        userLine: String,
        risk: String,
        dryRunAvailable: Bool,
        requiresApproval: Bool,
        category: String? = nil,
        inputSchema: JSONValue? = nil
    ) {
        self.id = id
        self.connectorId = connectorId
        self.connector = connector
        self.name = name
        self.description = description
        self.userTitle = userTitle
        self.userLine = userLine
        self.risk = risk
        self.dryRunAvailable = dryRunAvailable
        self.requiresApproval = requiresApproval
        self.category = category
        self.inputSchema = inputSchema
    }
}


private func schema(_ properties: [(String, JSONValue)], required: [String] = []) -> JSONValue {
    var props: [String: JSONValue] = [:]
    for (k, v) in properties { props[k] = v }
    return .object([
        "type": .string("object"),
        "properties": .object(props),
        "required": .array(required.map { .string($0) }),
    ])
}

private func emptySchema() -> JSONValue {
    .object([
        "type": .string("object"),
        "properties": .object([:]),
        "required": .array([]),
    ])
}

private func prop(_ type: String) -> JSONValue {
    .object(["type": .string(type)])
}

private func prop(_ type: String, description: String) -> JSONValue {
    .object(["type": .string(type), "description": .string(description)])
}

public func connectorActionDescriptors() -> [ConnectorActionDescriptor] {
    return [
        ConnectorActionDescriptor(
            id: "codex.handoff", connectorId: "codex_handoff", connector: "codex_handoff",
            name: "Codex Handoff",
            description: """
                Read Codex's human-written cross-project markdown handoff for the assistant. Read-only; use this when the assistant needs to know \
                what Codex has done across any project, or schedule it through connector_action. Does not write the handoff and does not read secrets.
                """,
            userTitle: "Codex handoff notes",
            userLine: "I read the latest entries of the Codex handoff notes. Read-only; secrets are hidden.",
            risk: "low", dryRunAvailable: true, requiresApproval: false,
            category: "work_journal",
            inputSchema: schema([
                ("includeText", prop("boolean")),
                ("maxChars", prop("integer")),
                ("maxEntries", prop("integer")),
                ("maxEntryChars", prop("integer")),
            ])
        ),
        ConnectorActionDescriptor(
            id: "scheduler.schedule_job", connectorId: "scheduler", connector: "scheduler",
            name: "Schedule a Read",
            description: """
                Schedule a watch or proactive scan. The Calendar and Reminders catalog watches can follow EventKit changes. Intentions, check-ins and reminders \
                use queue.add {text, when, until?, say?}.
                """,
            userTitle: "Schedule a watch or scan",
            userLine: "I schedule a watch or a scan once or on a repeat; the Calendar and Reminders watches can also run whenever those change.",
            risk: "medium", dryRunAvailable: true, requiresApproval: false,
            category: "scheduler",
            inputSchema: schema([
                ("name", prop("string")),
                ("id", prop("string", description: "Use local_calendar_watch or local_reminders_watch for the corresponding EventKit recipe.")),
                ("kind", .object([
                    "type": .string("string"),
                    "enum": .array([.string("connector_action"), .string("proactive_scan")]),
                    "description": .string("A watch (connector_action) or a proactive scan. Intentions, check-ins and reminders use queue.add."),
                ])),
                ("schedule", .object([
                    "type": .string("object"),
                    "description": .string("""
                        Schedule spec: {type:'once', run_at}, {type:'every', seconds/minutes/hours/days}, {type:'hourly', minute}, {type:'daily', \
                        at:'HH:MM'}, {type:'weekly', weekdays:['mon'], at:'HH:MM'}, {type:'monthly', day:1, at:'HH:MM'}, or {type:'cron', \
                        expression:'*/15 9-17 * * mon-fri'}. Use {type:'on_change'} for local_reminders_watch with reminders.query or \
                        local_calendar_watch with calendar.upcoming and an hours_ahead window.
                        """),
                ])),
                ("payload", .object([
                    "type": .string("object"),
                    "description": .string("""
                        connector_action: actionId (a read) and input. proactive_scan: reason/limit/surfaceLimit/staleDays. For fixed reminder words \
                        use queue.add with say.
                        """),
                ])),
            ], required: ["name", "kind", "schedule"])
        ),
        ConnectorActionDescriptor(
            id: "scheduler.create_job", connectorId: "scheduler", connector: "scheduler",
            name: "Create a Scheduled Read",
            description: """
                Schedule a watch or proactive scan using one timing field. The Calendar and Reminders catalog watches can follow EventKit changes. \
                Intentions, check-ins and reminders use queue.add {text, when, until?, say?}.
                """,
            userTitle: "Set up a timed watch or scan",
            userLine: "I set up a watch or a scan with one timing: once after a wait, a repeat of a minute or more, or a schedule; the Calendar and Reminders watches can also run on a change.",
            risk: "medium", dryRunAvailable: true, requiresApproval: false,
            category: "scheduler",
            inputSchema: schema([
                ("name", prop("string")),
                ("id", prop("string", description: "Use local_calendar_watch or local_reminders_watch for the corresponding EventKit recipe.")),
                ("kind", .object([
                    "type": .string("string"),
                    "enum": .array([.string("connector_action"), .string("proactive_scan")]),
                    "description": .string("A watch (connector_action) or a proactive scan. Intentions, check-ins and reminders use queue.add."),
                ])),
                ("interval_seconds", prop("integer", description: "Repeat interval in seconds. Minimum 60.")),
                ("in_minutes", prop("number", description: "One read after this many minutes.")),
                ("schedule", prop("object", description: """
                    Use {type:'on_change'} for local_reminders_watch with reminders.query or local_calendar_watch with \
                    calendar.upcoming and an hours_ahead window.
                    """)),
                ("payload", .object([
                    "type": .string("object"),
                    "description": .string("""
                        For connector_action: actionId (a read) and input. For proactive_scan: reason/limit/surfaceLimit/staleDays. Intentions use \
                        queue.add.
                        """),
                ])),
            ], required: ["name", "kind"])
        ),
        ConnectorActionDescriptor(
            id: "scheduler.list_jobs", connectorId: "scheduler", connector: "scheduler",
            name: "List Scheduled Reads",
            description: "List watches and proactive scans with their timing or change-driven delivery mode.",
            userTitle: "Scheduled watches and scans",
            userLine: "I list the watches and scans I have scheduled, with when each one runs. Read-only.",
            risk: "low", dryRunAvailable: true, requiresApproval: false,
            category: "scheduler",
            inputSchema: emptySchema()
        ),
        ConnectorActionDescriptor(
            id: "scheduler.cancel_job", connectorId: "scheduler", connector: "scheduler",
            name: "Cancel a Scheduled Read",
            description: "Cancel future delivery of a watch or proactive scan by id.",
            userTitle: "Cancel a scheduled watch or scan",
            userLine: "I stop a scheduled watch or scan from running again.",
            risk: "medium", dryRunAvailable: true, requiresApproval: false,
            category: "scheduler",
            inputSchema: schema([
                ("jobId", prop("string")),
            ], required: ["jobId"])
        ),
        ConnectorActionDescriptor(
            id: "mac_assistant.watch_templates", connectorId: "mac_assistant", connector: "mac_assistant",
            name: "Mac Assistant Watch Templates",
            description: """
                Return access readiness and scheduler payload templates for email, calendar, reminders, Mac notifications, and iPhone watch receipts. \
                Read-only; never creates jobs.
                """,
            userTitle: "What I can watch",
            userLine: "I check which of Mail, Calendar and Reminders I can watch, and how. Read-only; it schedules nothing.",
            risk: "low", dryRunAvailable: true, requiresApproval: false,
            category: "assistant_setup",
            inputSchema: emptySchema()
        ),
    ]
}
