import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
import DeskCore
import MacNerves
import NativeAgentShared
// Blueprint: | `AgentContactRoutes+Table.swift` | Checked contact Table reads and scoped writes with recorded evidence. |

extension AgentContactRoutes {
    /// Any saved contact with a table door reads the standing table. The rest of the Desk, and a piece on it, is read by a contact the user
    /// brought to the table or trusts; one that is not is told how to get there. The contact is read again after the read, under the contact
    /// store's lock, by the same write that records the read: no place or no record, no words.
    /// With `do`, a contact the user trusts changes the table: the grant is read again as the change lands.
    static func tableRead(_ arguments: [String: JSONValue], principal: AgentBridgePrincipal, dataRoot: URL) async -> (fields: [String: Any], failed: Bool) {
        let agent = PeerFacingIdentity.agentName
        let notAtTable: (fields: [String: Any], failed: Bool) = (["status": "not_at_table", "detail": """
            You are not at \(agent)'s table, so the Desk is not yours to read. Ask \(agent) with agent_message; \(agent) asks the user, \
            whose choice it is. Nothing was read.
            """], true)
        func project(_ value: JSONValue, failed: Bool) -> (fields: [String: Any], failed: Bool) {
            guard case .object(let fields) = value else { return (["result": value.foundationObject], failed) }
            return (fields.mapValues(\.foundationObject), failed)
        }
        func unknown(_ error: Error) -> (fields: [String: Any], failed: Bool) {
            (["status": "unavailable", "detail": """
                \(agent)'s contacts could not be read, so whether you are at the table is not known: \
                \(NativeAgentSecretRedactor.redactText(error.localizedDescription)). Nothing was read.
                """], true)
        }
        guard let peerID = principal.peerID else {
            return (["status": "refused", "detail": "Only a contact's own key reads the table. Nothing was read."], true)
        }
        let store = AgentPeerStore(dataRoot: dataRoot)
        let found: AgentPeerContact?
        do { found = try store.list().first { $0.id == peerID } }
        catch { return unknown(error) }
        guard let contact = found, contact.canReadTable else { return notAtTable }
        let table = arguments["do"] != nil
            || arguments["piece"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == BoardDocument.tableRef
        guard table || contact.atTable else { return notAtTable }
        if let action = arguments["do"] {
            let notTrusted = ToolFailureError("Only a contact the user trusts changes the table. Ask \(agent) with agent_message.",
                effects: .none, code: "not_trusted")
            let result: JSONValue
            do {
                guard contact.elevationAllowed else { throw notTrusted }
                let by = "peer:" + peerID
                guard let verb = action.stringValue, ["put", "cross", "remove"].contains(verb) else {
                    throw ToolFailureError("do must be put, cross or remove. Nothing changed.", effects: .none, code: "invalid_input")
                }
                result = try await SwiftToolDispatcher(dataRoot: dataRoot, allowProcessGlobalTools: false)
                    .tableChange(verb: verb, input: arguments.filter { $0.key != "do" }, by: by, contact: true) { apply in
                        let entry = AgentTableRead(at: Date(), piece: "table", title: "the table", action: verb)
                        return try store.recordTableWrite(peerID: peerID, entry, apply: apply) ?? .null
                    }
            } catch { result = ChatToolOutcome.failure(error: error, tool: "agent_desk", effects: .unknown) }
            if result.objectValue?["effects"] == .string("occurred") { return project(result, failed: false) }
            do {
                guard let now = try store.list().first(where: { $0.id == peerID }), now.canReadTable else { return notAtTable }
                guard now.elevationAllowed else {
                    return project(ChatToolOutcome.failure(error: notTrusted, tool: "agent_desk", effects: .none), failed: true)
                }
            } catch { return unknown(error) }
            if result == .null { return notAtTable }
            return project(result, failed: ToolResult(result).carriesFailureEvidence)
        }
        let read: JSONValue
        do { read = try await SwiftToolDispatcher(dataRoot: dataRoot, allowProcessGlobalTools: false).tableRead(input: arguments) }
        catch {
            do {
                guard let now = try store.list().first(where: { $0.id == peerID }), table ? now.canReadTable : now.atTable else {
                    return notAtTable
                }
            } catch { return unknown(error) }
            return project(ChatToolOutcome.failure(error: error, tool: "agent_desk", effects: ToolFailureError.Effects.none), failed: true)
        }
        let piece = read.objectValue?["piece"]?.objectValue
        let entry = AgentTableRead(at: Date(), piece: piece?["make_ref"]?.stringValue, title: piece?["title"]?.stringValue)
        do { guard try store.recordTableRead(peerID: peerID, entry, table: table) else { return notAtTable } }
        catch {
            return (["status": "unavailable", "detail": """
                The read could not be recorded on your contact (\(NativeAgentSecretRedactor.redactText(error.localizedDescription))), so its words \
                were not returned. Read again.
                """], true)
        }
        return project(read, failed: false)
    }
}
