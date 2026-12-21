import Foundation
import PersistenceCore
// Blueprint: | `AgentWorkspace+ReadReferences.swift` | Number a batch of workspace evidence references in the order they were read |

extension AgentWorkspace {
    package static func readReferences(workspace: WorkspaceOperation, _ reads: [(tool: String, input: [String: JSONValue], title: String)],
        dataRoot: URL) throws -> [JSONValue] {
        let keys = reads.map { read -> (String, String, String)? in
            guard let room = read.tool == "recent_trace_summary" ? "trace" : AgentScreen.commsFamily[read.tool],
                  let key = AgentScreen.key(.record(tool: read.tool, input: read.input, title: read.title)) else { return nil }
            return (room, key, read.title)
        }
        return try AgentScreen.withNames(workspace: workspace, dataRoot) { book in
            var numbers = try book.itemNumbers(keys.compactMap { entry in
                entry.map { ("item." + $0.0, $0.1, $0.2) }
            }).makeIterator()
            return keys.map { entry in
                guard let room = entry?.0, let number = numbers.next() else { return .null }
                return .string(room + ".\(number)")
            }
        }
    }

    package static func attachReadReferences(workspace: WorkspaceOperation, input: [String: JSONValue], result: JSONValue,
        dataRoot: URL) -> JSONValue {
        guard case .object(var root) = result, case .array(let messages)? = root["messages"] else { return result }
        let items = AgentWorkspaceMail.project(input: input, result: result).items
            .filter { if case .open(.record)? = $0.actions.first?.action { return true }; return false }
        let refs: [JSONValue]
        do { refs = try readReferences(workspace: workspace, items.compactMap { item in
            if case .open(.record(let reader, let bound, let title))? = item.actions.first?.action { return (reader, bound, title) }
            return nil
        }, dataRoot: dataRoot) }
        catch {
            root["read_ref_note"] = .string("Read references were not saved: \(error.localizedDescription)")
            return .object(root)
        }
        root["messages"] = .array(messages.map { value in
            guard case .object(var row) = value,
                  let index = items.firstIndex(where: { item in
                      guard case .open(.record(_, let bound, _))? = item.actions.first?.action else { return false }
                      return bound["message_id"] == row["message_id"]
                          && (bound["expected_account"] == nil || bound["expected_account"] == row["expected_account"])
                          && (bound["expected_message_id"] == nil || bound["expected_message_id"] == row["expected_message_id"])
                  }) else { return value }
            row["read_ref"] = refs[index]
            return .object(row)
        })
        root["read_ref_note"] = .string("Open an observed read_ref with app {item:read_ref}; its exact identity is bound server-side.")
        return .object(root)
    }
}
