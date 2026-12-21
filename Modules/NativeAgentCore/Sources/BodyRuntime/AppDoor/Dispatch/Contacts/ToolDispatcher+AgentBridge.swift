import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import ProviderRouting
// Blueprint: | `ToolDispatcher+AgentBridge.swift` | Execute driven-agent launches through admitted routes |

extension ToolDispatcher {

    static func drivenAgentLaunch(turn: Turn, surface: String, contact: AgentPeerContact?,
                                  name: String, dataRoot: URL) async -> DrivenAgentLaunch {
        let origin = SecurityOriginContext.currentTurn(turn: turn,
            surface: surface)
        let permission = await SecurityCenter(dataRoot: dataRoot)
            .drivenAgentLaunchPermission(origin: origin, turn: turn)
        if case .denied(let reason) = permission { return .refusal(reason) }
        let store = AgentPeerStore(dataRoot: dataRoot)
        let disconnected = DrivenAgentLaunch.refusal("\(name)'s selected contact is no longer available for this launch",
            remedy: .object(["kind": .string("inspect"),
                "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("agent.contacts")])]),
                "instruction": .string("Read the current contacts before requesting another send.")]))
        var problem = "\(name)'s installed executable could not be bound to its contact"
        do {
            let current = try contact.flatMap { contact in try store.list().first(where: { $0.id == contact.id }) }
            if contact != nil, current == nil { return disconnected }
            if let current, let row = AgentPeerStore.hostRowID(current.endpoint).flatMap(AgentHostDirectory.row(named:)),
               let line = row.commandLine {
                if row.isCodexBridge, current.transport == .mcpHost {
                    let bound = try row.currentProgram(for: current, store: store)
                    try bound.verify()
                    return .admitted(.init(permission: permission, executable: bound.path,
                        arguments: line.permissionFlags.map(permission.arguments) ?? []))
                }
                if let installed = row.resolveExecutable(line.executable) {
                    if installed != current.verifiedExecutablePath {
                        guard try store.approveExecutable(peerID: current.id, path: installed) else {
                            return disconnected
                        }
                    }
                    guard let bound = try store.list().first(where: { $0.id == current.id }) else { return disconnected }
                    if let path = bound.verifiedExecutablePath {
                        return .admitted(.init(permission: permission, executable: path,
                            arguments: line.permissionFlags.map(permission.arguments) ?? []))
                    }
                }
            }
        } catch {
            problem = "\(name)'s executable binding could not be reconciled: \(error.localizedDescription)"
        }
        return .refusal(problem,
            remedy: Repair.remedy(owner: "agents/peers.json peer:" + (contact?.id ?? name),
                nextCall: .object(["tool": .string("app"), "input": .object(["action": .string("agent.connect"),
                    "args": .object(["name": .string(contact.map { "peer:" + $0.id } ?? name)])])]), tap: nil))
    }
}
