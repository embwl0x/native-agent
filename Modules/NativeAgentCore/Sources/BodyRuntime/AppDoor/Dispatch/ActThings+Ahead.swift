import DeskCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ActThings+Ahead.swift` | The files a call names before it runs: the ones a file action is about to change (a folder it moves or puts away too), the literal files a command or script names, the command reading carried into dispatch, and the ones a call only reads or sends |

extension ActThings {
    struct Ahead: Sendable {
        var changes: Set<String> = []
        var commands: Set<String> = []
        var shell: [Command: Paths] = [:]
        var reads: Set<String> = []
    }

    static func ahead(of tool: String, input: [String: JSONValue], turn: Turn, dataRoot: URL) -> Ahead {
        var ahead = Ahead()
        func there(_ word: String, under base: URL?, named: Bool = false, folders: Bool = false) -> String? {
            guard word.utf8.count <= 1_024, named || word.contains("/") || word.contains("."), !word.contains("://"), !word.contains("\n") else { return nil }
            let path = place(word, under: base, dataRoot: dataRoot).path
            guard named || FileManager.default.fileExists(atPath: path), folders || !FileStanding.isPlainFolder(path) else { return nil }
            return path
        }
        func take(_ tool: String, _ input: [String: JSONValue]) {
            guard input["preview"] != .bool(true) else { return }
            if tool == "app", let steps = input["actions"]?.arrayValue, !steps.isEmpty {
                for step in steps { take(tool, ToolNameAliases.normalizedBatchStep(step.objectValue ?? [:])) }
                return
            }
            if tool == "app", let script = input["script"]?.nonblankString {
                let files = quoted(in: script).compactMap { there($0, under: nil) }
                let changes = KnowHow.named(in: script.replacing(/\bapp\./, with: "")).contains { AppActionBinding.declaredBinding($0)?.toolClass != .read }
                if changes { ahead.commands.formUnion(files) } else { ahead.reads.formUnion(files) }
                return
            }
            guard let action = (tool == "app" ? input["action"]?.nonblankString : ToolNameAliases.appAction(tool, input: input) ?? tool)
                .map(ToolNameAliases.actionKey), !finders.contains(action) else { return }
            let ran = ToolNameAliases.ranCall(tool, input: input), arguments = tool == "app" ? input["args"]?.objectValue ?? [:] : input
            let reading = (try? PermissionLaw.toolClass(ran.tool, input: ran.input, turn: turn)) == .read
            if ["shell", "bash"].contains(ran.tool), let text = ran.input[ShellArgs.cmdField.name]?.stringValue {
                let cwd = ToolDispatcher.builderResolveCwd(ran.input["cwd"]?.stringValue, dataRoot: dataRoot, workspaceDefault: true)
                let command = Command(text: text, cwd: ToolDispatcher.builderLaunchDirectory(cwd).path)
                let paths = ahead.shell[command] ?? command.paths()
                ahead.shell[command] = paths
                let files = paths.files.filter { FileManager.default.fileExists(atPath: $0) && !FileStanding.isPlainFolder($0) }
                if reading { ahead.reads.formUnion(files) } else { ahead.commands.formUnion(files) }
                return
            }
            let base = arguments["cwd"]?.nonblankString.map { place($0, under: nil, dataRoot: dataRoot) }
            if let patch = ran.input["patch"]?.stringValue {
                ahead.changes.formUnion(patch.split(separator: "\n").filter { $0.hasPrefix("--- ") || $0.hasPrefix("+++ ") }
                    .compactMap { there(ToolDispatcher.builderPatchHeaderPath(String($0)), under: base, named: true) })
            } else if !reading, AppActionBinding.declaredBinding(action)?.page == "files" {
                ahead.changes.formUnion(["path", "destination"].compactMap { arguments[$0]?.nonblankString.flatMap { there($0, under: base, named: true, folders: true) } })
            } else {
                ahead.reads.formUnion(strings(.object(arguments)).compactMap { there($0, under: base) })
            }
        }
        take(ToolNameAliases.canonical(tool), input)
        return ahead
    }

    private static func place(_ word: String, under base: URL?, dataRoot: URL) -> URL {
        if let base, !word.hasPrefix("/"), !word.hasPrefix("~") { return base.appendingPathComponent(word).standardizedFileURL }
        return NativeAgentWorkspaceRoot.resolveFileEntryPath(word, dataRoot: dataRoot)
    }

    private static func quoted(in script: String) -> [String] {
        script.matches(of: /"((?:[^"\\]|\\.)*)"|'((?:[^'\\]|\\.)*)'|`((?:[^`\\]|\\.)*)`/).prefix(200).compactMap { match in
            (match.output.1 ?? match.output.2 ?? match.output.3).map { said in
                String(said.replacing("\\n", with: "\n").replacing(/\\(.)/) { String($0.output.1) })
            }
        }
    }
}
