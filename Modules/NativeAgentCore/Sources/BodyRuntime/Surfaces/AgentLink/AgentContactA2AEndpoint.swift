import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `AgentContactA2AEndpoint.swift` | Authenticated A2A request admission, task and reply response handling. |

public struct AgentContactA2AEndpoint: Sendable {
    public enum Response: @unchecked Sendable {
        case json([String: Any], onSent: (@Sendable () async -> Void)? = nil, onFailed: (@Sendable () -> Void)? = nil)
        case stream(id: Any, events: AsyncStream<AgentContactEvent>, version: String,
                    metadata: JSONValue, onSent: @Sendable (AgentContactEvent) async -> Void, unfinished: @Sendable () -> Void,
                    settle: @Sendable (Bool) -> Void)

        func failed() {
            switch self {
            case .json(_, _, let onFailed): onFailed?()
            case .stream(_, _, _, _, _, let unfinished, let settle): unfinished(); settle(false)
            }
        }
    }
    let tasks: AgentContactTasks
    var port: UInt16 = 0

    public init(tasks: AgentContactTasks, port: UInt16 = 0) {
        self.tasks = tasks; self.port = port
    }

    public func handle(_ decoded: Any?, byteCount: Int, principal: AgentBridgePrincipal, version: String? = nil) async -> Response {
        let envelope = decoded as? [String: Any]
        let method = envelope?["method"] as? String ?? ""
        let wireVersion = method.contains("/") ? "0.3" : "1.0"
        if let version, !version.isEmpty {
            guard let pair = AgentA2AWire.canonicalVersion(version) else {
                return .json(NativeAgentA2AWire.error(envelope?["id"] ?? NSNull(), -32009, "Supported versions: 1.0, 0.3"))
            }
            if pair != wireVersion {
                return .json(NativeAgentA2AWire.error(envelope?["id"] ?? NSNull(), -32601, "Method does not belong to the requested A2A version"))
            }
        }
        let action = NativeAgentA2AWire.parse(decoded, byteCount: byteCount, defaultContext: principal.conversationID(protocolName: "a2a"))
        let id: Any
        switch action {
        case .response(let response): return .json(response)
        case .send(let send): id = send.rpcID
        case .get(let rpc, _), .subscribe(let rpc, _), .cancel(let rpc, _), .list(let rpc, _), .push(let rpc, _, _), .extended(let rpc): id = rpc
        }
        do {
            switch action {
            case .response(let value): return .json(value)
            case .extended:
                return .json(NativeAgentA2AWire.result(id, NativeAgentA2AWire.card(port: port, version: wireVersion, extended: true)))
            case .push(_, let operation, let params):
                let value = try await tasks.push(operation: operation, owner: principal.id, parameters: JSONValue(fromFoundation: params))
                guard let result = value.foundationObject as? [String: Any] else {
                    throw AgentA2AWire.WireError.invalid("push configuration result must be an object")
                }
                return .json(NativeAgentA2AWire.result(id, result))
            case .send(let send):
                let replayBytes = try JSONSerialization.data(withJSONObject: ["method": method, "params": envelope?["params"] ?? NSNull()],
                    options: .sortedKeys)
                let task = try await tasks.send(send, principal: principal, digest: SHA256Hex.of(replayBytes))
                if send.streaming {
                    return try await streamResponse(id: id, task: task.id, principal: principal, version: wireVersion)
                }
                let returned = send.blocking ? try await tasks.settled(task.id, owner: principal.id) : task
                return try await replyResponse(id: id, task: returned, principal: principal, version: wireVersion, sending: true)
            case .get(_, let task):
                let returned = try await tasks.get(task, owner: principal.id)
                return try await replyResponse(id: id, task: returned, principal: principal, version: wireVersion)
            case .subscribe(_, let task):
                if wireVersion == "1.0", try await tasks.get(task, owner: principal.id).state.terminal {
                    throw AgentContactFailure(code: -32004, message: "This task has ended; retrieve it with GetTask")
                }
                return try await streamResponse(id: id, task: task, principal: principal, version: wireVersion)
            case .cancel(_, let task):
                return .json(NativeAgentA2AWire.result(id, try NativeAgentA2AWire.project(try await tasks.cancel(task, owner: principal.id),
                    version: wireVersion)))
            case .list(_, let params):
                let listed = try await tasks.list(owner: principal.id, parameters: JSONValue(fromFoundation: params))
                guard let result = listed.foundationObject as? [String: Any] else {
                    throw AgentA2AWire.WireError.invalid("task list result must be an object")
                }
                return .json(NativeAgentA2AWire.result(id, result))
            }
        } catch let failure as AgentContactFailure {
            return .json(NativeAgentA2AWire.error(id, failure.code, failure.message))
        } catch {
            return .json(NativeAgentA2AWire.error(id, -32603, "Work could not be accepted. Do not send it again automatically."))
        }
    }

    private func heldResponse(principal: AgentBridgePrincipal, task: String) -> (AgentContactHeldResponse?, String?) {
        do {
            let held = try AgentContactHeldResponse(principal: principal, dataRoot: tasks.dataRoot, via: "a2a",
                reading: NativeAgentA2AWire.locator(task)?.request)
            return (held, nil)
        } catch {
            return (nil, NativeAgentSecretRedactor.redactText(error.localizedDescription))
        }
    }

    private func replyResponse(id: Any, task: AgentContactTask, principal: AgentBridgePrincipal,
                               version: String, sending: Bool = false) async throws -> Response {
        let (held, issue) = heldResponse(principal: principal, task: task.id)
        var heldError = issue
        var promised = false
        if let held, !task.state.terminal, let read = NativeAgentA2AWire.read(task.id, version: version) {
            do { promised = try held.keep(read, taskID: task.id) }
            catch { heldError = NativeAgentSecretRedactor.redactText(error.localizedDescription) }
        }
        var projected: [String: Any]
        do { projected = try NativeAgentA2AWire.project(task, version: version, held: promised, heldError: heldError) }
        catch {
            held?.settle(false)
            throw error
        }
        if let held, case .object(let fields) = held.metadata, !fields.isEmpty { projected["metadata"] = held.metadata.foundationObject }
        let fetched = replyAcknowledgement(task)
        return .json(NativeAgentA2AWire.result(id, sending && version == "1.0" ? ["task": projected] : projected),
            onSent: { await fetched?(); held?.settle(true) }, onFailed: {
                held?.settle(false)
                if sending { NativeAgentA2AWire.read(task.id, version: version)?.left(task.id, held: held) }
            })
    }

    private func streamResponse(id: Any, task: String, principal: AgentBridgePrincipal, version: String) async throws -> Response {
        let events = try await tasks.subscribe(task, owner: principal.id)
        let (held, issue) = heldResponse(principal: principal, task: task)
        let metadata = held?.metadata ?? .object(["held": .bool(false), "held_error": .string(issue ?? "")])
        return .stream(id: id, events: events, version: version, metadata: metadata,
            onSent: eventAcknowledgement, unfinished: {
                NativeAgentA2AWire.read(task, version: version)?.left(task, held: held)
            }, settle: { held?.settle($0) })
    }

    private func replyAcknowledgement(_ task: AgentContactTask) -> (@Sendable () async -> Void)? {
        guard task.state == .completed, !task.text.isEmpty || !task.parts.isEmpty || task.delegatedCompletions?.isEmpty == false else { return nil }
        let prose = task.parts.isEmpty ? task.text : Self.prose(task.parts)
        let files = task.parts.contains(where: \.isAttachment) || task.delegatedCompletions?.isEmpty == false
        return { tasks.recordReplyFetch(task, prose: prose, files: files) }
    }

    private func eventAcknowledgement(_ event: AgentContactEvent) async {
        switch event {
        case .snapshot(let task):
            await replyAcknowledgement(task)?()
        case .artifact(let task, let artifactID, let parts, let append, let last):
            guard !parts.isEmpty else { return }
            let prose = artifactID == task.id + "-reply" ? Self.prose(parts) : ""
            let files = last && !append && task.text.isEmpty && parts.contains(where: \.isAttachment)
                && task.replyArtifacts(task.parts).last?.id == artifactID
            tasks.recordReplyFetch(task, prose: prose, files: files)
        case .status:
            break
        }
    }

    private static func prose(_ parts: [AgentContactPart]) -> String {
        parts.compactMap { part in
            if case .text(let text) = part { return text }
            return nil
        }.joined(separator: "\n")
    }
}
