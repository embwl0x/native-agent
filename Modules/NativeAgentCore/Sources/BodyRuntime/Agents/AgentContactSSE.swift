import Foundation
import Network
import PersistenceCore
// Blueprint: | `AgentContactSSE.swift` | A2A event-stream framing, delivery acknowledgement and subscription settlement. |

public enum AgentContactSSE {
    static func envelope(_ event: AgentContactEvent, id: Any, version: String, metadata: JSONValue) throws -> [String: Any] {
        var envelope = NativeAgentA2AWire.event(event, id: id, version: version)
        guard envelope["error"] == nil else {
            throw AgentContactFailure(code: -32603, message: "The task update could not be encoded; no reply was acknowledged")
        }
        guard var result = envelope["result"] as? [String: Any] else {
            throw AgentContactFailure(code: -32603, message: "The task update has no result; held messages remain undelivered")
        }
        if case .object(let fields) = metadata, !fields.isEmpty {
            if version == "1.0" {
                let key: String
                switch event {
                case .snapshot: key = "task"
                case .status: key = "statusUpdate"
                case .artifact: key = "artifactUpdate"
                }
                guard var payload = result[key] as? [String: Any] else {
                    throw AgentContactFailure(code: -32603, message: "The task update has no payload; held messages remain undelivered")
                }
                payload["metadata"] = metadata.foundationObject
                result[key] = payload
            } else { result["metadata"] = metadata.foundationObject }
        }
        envelope["result"] = result
        return envelope
    }

    static func frame(_ event: AgentContactEvent, id: Any, version: String = "0.3", rest: Bool = false,
                      metadata: JSONValue = .object([:])) throws -> Data {
        var envelope = try Self.envelope(event, id: id, version: version, metadata: metadata)
        if version == "0.3", let result = envelope["result"] as? [String: Any] {
            envelope["result"] = try NativeAgentA2AWire.project(result, version: version)
        }
        guard let result = envelope["result"] as? [String: Any] else {
            throw AgentContactFailure(code: -32603, message: "The stream frame has no result; no reply was acknowledged")
        }
        let json = try JSONSerialization.data(withJSONObject: rest ? result : envelope, options: [.sortedKeys])
        var frame = Data("data: ".utf8); frame.append(json); frame.append(Data("\n\n".utf8))
        return frame
    }

    public static func write(_ connection: NWConnection, id: Any, events: AsyncStream<AgentContactEvent>, version: String = "0.3", rest: Bool = false,
                             metadata: JSONValue, onSent: @escaping @Sendable (AgentContactEvent) async -> Void,
                             settle: @escaping @Sendable (Bool) -> Void) {
        // IDs are immutable strings or integers validated by the wire parser. Carry a value type into the writer task, not Foundation's Any graph.
        let rpcID: JSONValue = (id as? String).map(JSONValue.string) ?? .int((id as? NSNumber)?.int64Value ?? 0)
        let worker = Task {
            var written = false
            defer { if !written { settle(false) }; connection.cancel() }
            do {
                try await send(Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n".utf8),
                    on: connection)
                for await event in events {
                    try Task.checkCancellation()
                    try await send(frame(event, id: rpcID.foundationObject, version: version, rest: rest,
                        metadata: written ? .object([:]) : metadata), on: connection)
                    if !written { written = true; settle(true) }
                    await onSent(event)
                    if version == "1.0" {
                        switch event {
                        case .snapshot(let task), .status(let task, _):
                            if task.state.terminal || task.state == .inputRequired { return }
                        case .artifact: break
                        }
                    }
                }
            } catch { /* Only this subscriber ended. Task truth is unchanged. */ }
        }
        // Preserve the listener's state handler and connection bookkeeping. Receive EOF is a half-close, so only a failed or closed connection cancels this
        // subscriber before its final event has been sent.
        let previous = connection.stateUpdateHandler
        connection.stateUpdateHandler = { state in
            previous?(state)
            switch state {
            case .failed, .cancelled: worker.cancel()
            default: break
            }
        }
        switch connection.state {
        case .failed, .cancelled: worker.cancel()
        default: break
        }
    }

    static func send(_ data: Data, on connection: NWConnection) async throws {
        // finish is idempotent: cancellation and Network completion claim the same send, including cancellation before the operation starts.
        let completion = AsyncThrowingStream<Void, Error>.makeStream()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            connection.send(content: data, completion: .contentProcessed { error in
                completion.continuation.finish(throwing: error)
            })
            var iterator = completion.stream.makeAsyncIterator()
            _ = try await iterator.next()
        } onCancel: {
            completion.continuation.finish(throwing: CancellationError())
            connection.cancel()
        }
    }
}
