import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore

// Blueprint: | `AgentContactTasks+Bridge.swift` | Builder ingress shares retained task admission. |

public struct AgentContactBridgeInput: Codable, Sendable {
    public let principal: AgentBridgePrincipal
    public let persona: String?
    public let ownedSessionID: String?
    public let originID: String?
}

extension AgentContactTasks {
    func sendBridge(context: String, request: String, principal: AgentBridgePrincipal, digest: String,
                    binding: AgentContactBridgeInput, onSettled: @escaping @Sendable () async -> Void,
                    operation: @escaping @Sendable (@escaping @Sendable (String,
                        String) async throws -> Void) async throws -> AgentContactOutcome) async throws -> AgentContactTask {
        guard bridgeIsActive else { throw CancellationError() }
        let id = "na3.\(context).\(request)"
        guard NativeAgentA2AWire.locator(id) != nil else {
            throw AgentContactFailure(code: -32602, message: "The bridge task identity is invalid; nothing was admitted.")
        }
        let key = AgentPeerReplayClaimStore.key(principal: principal.id, protocolName: "builder", messageID: id)
        let admission = try await claimAdmission(key, digest: digest) { claim -> (task: AgentContactTask, execute: Bool) in
            switch claim {
            case .claimed: break
            case .replay: return (try get(id, owner: principal.id), false)
            default: throw AgentContactFailure(code: -32004,
                message: "This request is already active or was used for different content. Read its retained task; do not resend.")
            }
            let saved = try retainedTasks(id: id, owner: principal.id)
            guard records[id] == nil, saved.isEmpty else {
                throw AgentContactFailure(code: -32602, message: "This request already has retained task evidence. Read its result; do not resend.")
            }
            if records.count >= capacity {
                guard let oldest = order.first(where: { records[$0]?.task.state.terminal == true }) else {
                    throw AgentContactFailure(code: -32004, message: "Too much work is active. Try again later.")
                }
                records.removeValue(forKey: oldest)
                order.removeAll { $0 == oldest }
                pushConfigs.removeValue(forKey: oldest)
            }
            var task = AgentContactTask(id: id, context: context, owner: principal.id)
            task.lifeID = try DataRootLife.current(in: dataRoot)
            task.bridgeInput = binding
            try retain(task)
            return (task, true)
        }
        guard admission.execute else { return admission.task }
        var task = admission.task
        records[id] = Record(task: task)
        order.append(id)
        if let detail = claims.recordReceipt(key: key, digest: digest, receipt: ["taskID": id]) {
            task.detail = detail
            try retain(task)
            records[id]?.task = task
        }
        startWorker(id, onSettled: onSettled) {
            try await operation { session, run in try await self.bindRun(id, session: session, run: run) }
        }
        return task
    }

    func settledBridge(_ id: String, owner: String) async throws -> AgentContactTask {
        if let worker = records[id]?.worker { await worker.value }
        return try get(id, owner: owner)
    }
}
