import Foundation
import NativeAgentCore
import PersistenceCore
import Darwin
// Blueprint: | `LocalConnectorActions.swift` | File/system handlers; `nativeReadOnly` selects seven native/slash tools |


public typealias ConnectorInvocation =
    @Sendable (_ input: [String: JSONValue], _ ctx: ConnectorActionContext) -> JSONValue

public struct LocalConnectorActions: Sendable {
    private let handlers: [String: ConnectorInvocation]
    private let sideEffecting: Set<String>
    private let trivialVerify: Set<String>

    public init(
        handlers: [String: ConnectorInvocation],
        sideEffecting: Set<String> = [],
        trivialVerify: Set<String> = []
    ) {
        self.handlers = handlers
        self.sideEffecting = sideEffecting
        self.trivialVerify = trivialVerify
    }

    public func canHandle(_ tool: String) -> Bool { handlers[tool] != nil }

    public func isSideEffecting(_ tool: String) -> Bool { sideEffecting.contains(tool) }

    public func isTrivialVerify(_ tool: String) -> Bool { trivialVerify.contains(tool) }

    public func run(_ tool: String, input: [String: JSONValue], ctx: ConnectorActionContext) -> JSONValue? {
        guard let h = handlers[tool] else { return nil }
        return h(input, ctx)
    }

    public static func saveAttachment(_ attachment: (filename: String, data: Data),
        input: [String: JSONValue], ctx: ConnectorActionContext) throws -> JSONValue {
        let folder = NativeAgentWorkspaceRoot.resolveFileMutationPath(input["path"]?.stringValue ?? "",
            dataRoot: ctx.dataRoot ?? PersistenceCore.defaultDataRoot())
        let filename = attachment.filename
        guard !filename.isEmpty, filename != ".", filename != "..", !filename.contains("/"), !filename.contains("\0") else {
            return FileSystemActions.errResult("Attachment filename is not a safe file name.", code: "bad_input")
        }
        let name = filename as NSString
        var number = 1
        while true {
            let suffix = number == 1 ? "" : " \(number)"
            let target = folder.appendingPathComponent(number == 1 ? filename
                : (name.pathExtension.isEmpty ? filename : name.deletingPathExtension) + suffix
                    + (name.pathExtension.isEmpty ? "" : "." + name.pathExtension))
            if let refusal = FileSystemActions.mutationRefusal(target, ctx) { return refusal }
            do {
                try FileSystemActions.publishNewAttachment(attachment.data, at: target)
                return .object(["status": .string("completed"), "path": .string(target.path),
                    "size": .int(Int64(attachment.data.count))])
            } catch VerifiedPath.Failure.posix(EEXIST) { number += 1 }
            catch let failure as VerifiedPath.Failure { return FileSystemActions.errResult(failure.message, code: failure.code) }
            catch is CancellationError { throw CancellationError() }
            catch let failure as ToolFailureError { throw failure }
            catch { return FileSystemActions.errResult(error.localizedDescription, code: "attachment_save_failed") }
        }
    }

    public static let fileSystemDefault = LocalConnectorActions(
        handlers: [
            "read_file":    { FileSystemActions.readFile($0, $1, retain: nil) },
            "file_excerpt": { FileSystemActions.fileExcerpt($0, $1) },
            "write_file":   { FileSystemActions.writeFile($0, $1) },
            "move_file":    { FileSystemActions.transferFile($0, $1, copy: false) },
            "copy_file":    { FileSystemActions.transferFile($0, $1, copy: true) },
            "trash_file":   { FileSystemActions.trashFile($0, $1) },
            "list_dir":     { FileSystemActions.listDir($0, $1) },
            "file_info":    { FileSystemActions.fileInfo($0, $1) },
            "system_info":  { input, _ in FileSystemActions.systemInfo(input) },
            "grep":               { FileSystemActions.grep($0, $1) },
            "git_status":         { FileSystemActions.gitStatus($0, $1) },
            "git_diff":           { FileSystemActions.gitDiff($0, $1) },
            "git_log":            { FileSystemActions.gitLog($0, $1) },
            "repo_dirty_summary": { FileSystemActions.repoDirtySummary($0, $1) },
            "persona_read":        { PersonaSystemActions.personaRead($0, $1) },
            "persona_list_skills": { PersonaSystemActions.personaListSkills($0, $1) },
            "workspace_list":      { PersonaSystemActions.workspaceList($0, $1) },
            "time_now":            { PersonaSystemActions.timeNow($0, $1) },
        ],
        sideEffecting: ["write_file", "move_file", "copy_file", "trash_file"],
        trivialVerify: [
            "read_file", "file_excerpt", "list_dir", "file_info", "system_info",
            "grep", "git_status", "git_diff", "git_log", "repo_dirty_summary",
            "persona_read", "persona_list_skills", "workspace_list", "time_now",
        ]
    )

    public static let nativeReadOnly = nativeRegistration.actions
    package static let nativeActionRecords = nativeRegistration.records

    private static let nativeRegistration: (actions: LocalConnectorActions, records: [NativeActionRecord]) = {
        let names = [
            ("time_now", "Current Time"),
            ("system_info", "System Info"),
            ("workspace_list", "List Workspace"),
            ("persona_list_skills", "List Persona Skills"),
            ("persona_read", "Read Persona File"),
            ("read_file", "Read File"),
            ("file_excerpt", "Read File Excerpt"),
        ]
        var handlers: [String: ConnectorInvocation] = [:]
        var records: [NativeActionRecord] = []
        for (id, name) in names {
            guard let handler = fileSystemDefault.handlers[id], !fileSystemDefault.isSideEffecting(id) else { continue }
            handlers[id] = handler
            records.append(NativeActionRecord(id: id, name: name, kind: "dispatcher", risk: "low",
                requiresApproval: false, dryRunAvailable: true))
        }
        return (LocalConnectorActions(handlers: handlers, trivialVerify: fileSystemDefault.trivialVerify.intersection(handlers.keys)), records)
    }()
}
