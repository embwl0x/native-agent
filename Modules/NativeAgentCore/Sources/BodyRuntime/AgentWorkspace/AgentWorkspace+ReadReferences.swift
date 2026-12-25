import Foundation
import MacNerves
import PersistenceCore
// Blueprint: | `AgentWorkspace+ReadReferences.swift` | Number a batch of workspace evidence references in the order they were read |

extension AgentWorkspace {
    package static func readReferences(workspace: WorkspaceOperation, _ reads: [(tool: String, input: [String: JSONValue], title: String)],
        dataRoot: URL) throws -> [JSONValue] {
        let keys = reads.map { read -> (String, String, String)? in
            guard let room = read.tool == "trace_receipts" ? "trace" : AgentScreen.commsFamily[read.tool],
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
        guard case .object(var root) = result, case .array(var messages)? = root["messages"], !messages.isEmpty else { return result }
        let items = AgentWorkspaceMail.project(input: MailMessage.flat(input), result: result).items
        var indices: [Int] = []
        var reads: [(tool: String, input: [String: JSONValue], title: String)] = []
        for (index, item) in items.enumerated() {
            guard case .open(.record(let reader, let bound, let title))? = item.actions.first?.action else { continue }
            indices.append(index)
            reads.append((reader, bound, title))
        }
        guard !reads.isEmpty else { return result }
        let refs: [JSONValue]
        do { refs = try readReferences(workspace: workspace, reads, dataRoot: dataRoot) }
        catch {
            root["read_ref_note"] = .string("Read references were not saved: \(error.localizedDescription)")
            return .object(root)
        }
        for (index, ref) in zip(indices, refs) {
            guard case .object(var row) = messages[index] else { continue }
            row["read_ref"] = ref
            messages[index] = .object(row)
        }
        root["messages"] = .array(messages)
        root["read_ref_note"] = .string("Open with app {item:read_ref}.")
        return .object(root)
    }
}
