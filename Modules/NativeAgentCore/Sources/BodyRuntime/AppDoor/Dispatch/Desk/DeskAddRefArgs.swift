import DeskCore
import PersistenceCore
// Blueprint: | `DeskAddRefArgs.swift` | Declared arguments for `DeskAddRefArgs` |

struct DeskAddRefArgs: DoorArgs {
    private static let kinds = DeskRefKind.requestTokens
    static let refKindField = DoorFieldDescriptor.choice("ref_kind", kinds, "\(kinds.joined(separator: " | ")).", required: true)
    static let pathField = DoorFieldDescriptor.string("path", "file: path.")
    static let lineField = DoorFieldDescriptor("line", ToolSchema.intSchema("file: optional line number."), required: false)
    static let labelField = DoorFieldDescriptor.string("label", "file/commit: optional label.")
    static let shaField = DoorFieldDescriptor.string("sha", "commit: commit sha.")
    static let repoField = DoorFieldDescriptor.string("repo", "commit/gh_issue/gh_pr: repository.")
    static let numberField = DoorFieldDescriptor("number", ToolSchema.intSchema("gh_issue/gh_pr: issue/PR number."), required: false)
    static let titleField = DoorFieldDescriptor.string("title", "gh_issue/gh_pr/url: optional title.")
    static let statusField = DoorFieldDescriptor.string("status", "commit/gh_issue/gh_pr/approval: optional status.")
    static let checksField = DoorFieldDescriptor.string("checks", "gh_pr: optional CI checks summary.")
    static let urlField = DoorFieldDescriptor.string("url", "url: the URL.")
    static let nameField = DoorFieldDescriptor.string("name", "agent: agent name.")
    static let handoffIDField = DoorFieldDescriptor.string("handoff_id", "agent: ask ID from agent.jobs with name=agent and session_id.")
    static let sessionIDField = DoorFieldDescriptor.string("session_id", "agent: optional session id.")
    static let idField = DoorFieldDescriptor.string("id", "approval/trace: the id.")
    static let traceKindField = DoorFieldDescriptor.string("trace_kind", "trace: optional trace kind.")
    static let textField = DoorFieldDescriptor.string("text", "note: the note text.")
    static let doorFields = [
        DeskUpdateItemArgs.handleField, refKindField, pathField, lineField, labelField, shaField,
        repoField, numberField, titleField, statusField, checksField, urlField,
        nameField, handoffIDField, sessionIDField, idField, traceKindField,
        textField
    ]

    let handle: String
    let refKind: String
    let fields: [String: JSONValue]

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        handle = try door.thingID(DeskUpdateItemArgs.handleField)!
        refKind = try door.string(Self.refKindField)!
        var fields: [String: JSONValue] = [:]
        for field in Self.doorFields where field.name != DeskUpdateItemArgs.handleField.name && field.name != Self.refKindField.name {
            if field.name == Self.lineField.name || field.name == Self.numberField.name {
                fields[field.name] = try door.int(field).map { .int(Int64($0)) }
            } else {
                fields[field.name] = try door.value(field)
            }
        }
        self.fields = fields
    }
}
