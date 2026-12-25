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
        let key = Self.messageKey(principal: principal.id, protocolName: "builder", messageID: id)
        if let taken = try taskTaken(by: key, digest: digest) { return try get(taken, owner: principal.id) }
        var created = AgentContactTask(id: id, context: context, owner: principal.id)
        created.bridgeInput = binding
        let task = try admit(created, for: key, digest: digest)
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
