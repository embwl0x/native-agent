import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `Projects+Paths.swift` | Bind explicit project names to unambiguous existing roots before file and command authorization |

extension Projects {
    static func resolving(_ arguments: [String: JSONValue], action: AppAction, dataRoot: URL, turn: Turn,
                          surface: String) async throws -> [String: JSONValue] {
        let keys: [String]
        switch action.id {
        case "shell.run", "shell.bash", "files.patch": keys = ["cwd"]
        case "swift.build", "swift.test": keys = ["package_path"]
        case "git.status", "git.diff", "git.log", "git.summary": keys = ["path"]
        case "files.read", "files.list", "files.info", "files.excerpt", "files.grep", "files.write", "files.copy", "files.move", "files.trash":
            keys = ["path", "paths", "destination"]
        default: return arguments
        }
        let prefix = "project://"
        let requested = keys.compactMap { arguments[$0] }.flatMap { $0.arrayValue ?? [$0] }
            .compactMap(\.stringValue).filter { $0.hasPrefix(prefix) }
        guard !requested.isEmpty else { return arguments }
        let known = try await roots(dataRoot: dataRoot, turn: turn, surface: surface)
        var paths = [String: String]()
        for path in requested {
            let suffix = path.dropFirst(prefix.count)
            let name = String(suffix.prefix { $0 != "/" })
            let choices = known.places.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            guard choices.count == 1, let place = choices.first else {
                throw ToolFailureError("I need one project named \(name). Check git.summary with project * and use an absolute path.",
                                       effects: .none, code: "project_not_unique")
            }
            let rest = suffix.dropFirst(name.count)
            guard !rest.split(separator: "/").contains(".."), !rest.utf8.contains(0) else {
                throw ToolFailureError("Use a path inside the project.", effects: .none, code: "bad_input")
            }
            paths[path] = place.path + String(rest)
        }
        func resolved(_ value: JSONValue) -> JSONValue {
            guard let literal = value.stringValue, let path = paths[literal] else { return value }
            return .string(path)
        }
        var result = arguments
        for key in keys {
            guard let value = arguments[key] else { continue }
            if let values = value.arrayValue { result[key] = .array(values.map(resolved)) }
            else { result[key] = resolved(value) }
        }
        return result
    }
}
