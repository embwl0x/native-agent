import Foundation
import PersistenceCore
// Blueprint: | `DeskAddRefArgs.swift` | Declared arguments for `DeskAddRefArgs` |

struct DeskAddRefArgs: DoorArgs {
    static let refKindField = DoorFieldDescriptor("ref_kind", ToolSchema.enumStringSchema(["file", "commit", "gh_issue", "gh_pr", "url", "agent", "approval", "trace", "note"],
        "file | commit | gh_issue | gh_pr | url | agent | approval | trace | note."), required: true)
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
    static let handoffIDField = DoorFieldDescriptor.string("handoff_id", "agent: optional handoff id.")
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
    let path: String?
    let line: Int?
    let label: String?
    let sha: String?
    let repo: String?
    let number: Int?
    let title: String?
    let status: String?
    let checks: String?
    let url: String?
    let name: String?
    let handoffID: String?
    let sessionID: String?
    let id: String?
    let traceKind: String?
    let text: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        handle = try door.string(DeskUpdateItemArgs.handleField)!
        refKind = try door.string(Self.refKindField)!
        path = try door.string(Self.pathField)
        line = try door.int(Self.lineField)
        label = try door.string(Self.labelField)
        sha = try door.string(Self.shaField)
        repo = try door.string(Self.repoField)
        number = try door.int(Self.numberField)
        title = try door.string(Self.titleField)
        status = try door.string(Self.statusField)
        checks = try door.string(Self.checksField)
        url = try door.string(Self.urlField)
        name = try door.string(Self.nameField)
        handoffID = try door.string(Self.handoffIDField)
        sessionID = try door.string(Self.sessionIDField)
        id = try door.string(Self.idField)
        traceKind = try door.string(Self.traceKindField)
        text = try door.string(Self.textField)
    }
}
