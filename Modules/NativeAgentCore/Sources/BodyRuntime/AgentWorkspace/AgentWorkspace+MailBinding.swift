import Foundation
import MacNerves
import PersistenceCore
// Blueprint: | `AgentWorkspace+MailBinding.swift` | Resolve bound Mail arguments from workspace references |

extension AgentWorkspace {
    package static let namesRows: Set<String> = ["mail.recent", "mail.search", "mail.senders"]
    package static let takesNames: Set<String> = ["mail.read", "mail.triage"]

    package static func bindMail(workspace: WorkspaceOperation, _ input: [String: JSONValue], dataRoot: URL) -> [String: JSONValue] {
        let batch = input["items"] != nil
        let items: [JSONValue]
        if batch {
            guard case .array(let rows)? = input["items"], (1...10).contains(rows.count) else { return input }
            items = rows
        } else { items = [.object(input)] }
        var bound = input
        bound["items"] = .array(items.map { item in
            guard case .object(let row) = item, case .string(let name)? = row["name"] else { return item }
            let action: AgentWorkspaceAction?
            do { action = try AgentScreen.namedAction(workspace: workspace, name, dataRoot: dataRoot) }
            catch {
                var refused = row
                refused["binding_error"] = .string(AgentScreen.nameFailure(error))
                return .object(refused)
            }
            let parts = name.split(separator: ".")
            let edits: Set<String> = batch ? ["name", "body_offset", "mark_read", "flagged", "archive"]
                : ["name", "index", "filename", "destination"]
            guard Set(row.keys).isSubset(of: edits), parts.count == 2, parts[0] == "mail", let n = Int(parts[1]),
                  n > 0, case .open(let place)? = action,
                  case .record("mail.recent", let locator, _) = place else {
                var refused = row
                refused["binding_error"] = .string(Set(row.keys).isSubset(of: edits)
                    ? "name must be a currently observed mail.N home item name; refresh page:mail to obtain one."
                    : """
                        A home item name cannot be combined with exact locator fields. Omit name to use message_id, expected_message_id and expected_account, \
                        or use only the observed mail.N name plus edits.
                        """)
                return .object(refused)
            }
            var selected = locator.filter { MailReadLocator.fields.contains($0.key) }
            selected["scope"] = locator["scope"] ?? locator["mailbox"] ?? .string("inbox")
            selected.merge(row) { _, new in new }
            return .object(selected)
        })
        if !batch, case .array(let rows)? = bound["items"], case .object(let row)? = rows.first { return row }
        return bound
    }
}
