import Darwin
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Network
import Security
import Synchronization
// Blueprint: | `ToolPrimitiveBroker+Connections.swift` | Socket and listener lifecycle |

extension ToolPrimitiveBroker {
    static func outgoing(_ args: [String: JSONValue]) throws -> Data {
        guard args["text"] != nil else { return try data(args) }
        guard case .string(let text)? = args["text"], !text.isEmpty, text.utf8.count <= byteLimit else {
            throw Self.inputFailure("invalid_send_text", field: "text", accepted: "a nonempty UTF-8 string of at most 4 MiB; omit text to send base64 bytes")
        }
        return Data(text.utf8)
    }

    func text(_ args: [String: JSONValue], _ key: String) throws -> String {
        guard case .string(let text)? = args[key], !text.isEmpty else { throw Self.inputFailure("missing_primitive_field", field: key,
            accepted: "a nonempty string") }
        return text
    }
    func port(_ args: [String: JSONValue], zero: Bool) throws -> NWEndpoint.Port {
        guard case .int(let value)? = args["port"], value >= (zero ? 0 : 1), let raw = UInt16(exactly: value),
              let port = NWEndpoint.Port(rawValue: raw) else { throw Self.inputFailure("invalid_network_port", field: "port",
                  accepted: "an integer from \(zero ? 0 : 1) to 65535") }
        return port
    }
    static func data(_ args: [String: JSONValue]) throws -> Data {
        guard case .string(let base64)? = args["base64"], let data = Data(base64Encoded: base64), data.count <= byteLimit else {
            throw sendLimitFailure
        }
        return data
    }
    static var sendLimitFailure: ToolFailureError {
        inputFailure("invalid_send_base64", field: "base64", accepted: "a base64 string decoding to at most 4 MiB; alternatively pass nonempty text")
    }

    func network(_ operation: String, args: [String: JSONValue], fetch: Bool = false, buffered: Bool = false,
                         onActivity: (@Sendable () -> Void)?) async throws -> JSONValue {
        try Task.checkCancellation()
        guard !closed || fetch else { throw CancellationError() }
        switch operation {
        case "network.connect" where args["path"] != nil:
            try checkConnectionCapacity()
            let id = UUID().uuidString
            connections[id] = NWConnection(to: .unix(path: try socketPath(args)), using: .tcp)
            try await ready(id, onActivity: onActivity)
            guard !closed, connections[id] != nil else { throw CancellationError() }
            return .object(["id": .string(id)])
        case "network.connect", "network.listen":
            let host = try text(args, "host"), address = try await address(host, publicOnly: args["publicOnly"] == .bool(true), fetch: fetch),
                port = try port(args, zero: operation == "network.listen")
            try Task.checkCancellation()
            guard !closed || fetch else { throw CancellationError() }
            let parameters: NWParameters
            if args["transport"] == .string("udp") { parameters = .udp }
            else { parameters = Self.tcpParameters(host: host, secure: args["tls"] == .bool(true) && operation == "network.connect") }
            let id = UUID().uuidString
            if operation == "network.connect" {
                try checkConnectionCapacity()
                connections[id] = NWConnection(host: NWEndpoint.Host(address), port: port, using: parameters)
                if fetch { fetchConnections.insert(id) }
                try await ready(id, onActivity: onActivity)
                guard !closed || fetch, connections[id] != nil else { throw CancellationError() }
                return .object(["id": .string(id)])
            }
            guard permissions.contains(.flag(.network)) || NetworkAddress.loopback(address) && permissions.contains(.flag(.networkLocalhost)) else {
                throw denied("Listening requires the declared inbound network reach.",
                    "Declare network_localhost for a loopback listener or network for a listener beyond loopback.")
            }
            parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(address), port: port)
            let listener = try NWListener(using: parameters, on: port)
            listeners[id] = (socket: listener, admitted: false)
            listener.newConnectionHandler = { connection in Task { await self.incoming(connection, listener: id) } }
            do {
                try await networkReply(onActivity: onActivity, cancel: { listener.cancel() }) { (done: AsyncThrowingStream<Void, Error>.Continuation) in
                    listener.stateUpdateHandler = { state in
                        if case .ready = state { done.yield(()); done.finish() }
                        if case .failed(let error) = state { done.finish(throwing: error); Task { await self.arrive(id, .failed(error)) } }
                        if case .cancelled = state { done.finish(throwing: CancellationError()) }
                    }
                    listener.start(queue: self.queue)
                }
                try Task.checkCancellation()
                guard !closed, listeners[id] != nil else { throw CancellationError() }
                listeners[id]?.admitted = true
                if inbox[id]?.isEmpty == false { announce(id) }
                return .object(["id": .string(id), "port": .int(Int64(listener.port?.rawValue ?? port.rawValue))])
            } catch {
                closeListener(id)
                throw error
            }
        case "network.accept":
            let id = try text(args, "id")
            guard listeners[id]?.admitted == true else { throw Self.inputFailure("invalid_handle", field: "id",
                accepted: "a live network.listen id from this ability", detail: "This ability does not own that listener.") }
            guard let arrival = try await next(id, buffered: buffered, onActivity: onActivity) else { return .object(["pending": .bool(false)]) }
            switch arrival {
            case .accepted(let accepted):
                try await ready(accepted, onActivity: onActivity)
                pump(accepted)
                var reply: [String: JSONValue] = ["id": .string(accepted)]
                if held != nil {
                    reply["pending"] = .bool(inbox[id]?.contains { if case .accepted = $0 { true } else { false } } == true)
                }
                return .object(reply)
            case .failed(let error): throw error
            default: throw CancellationError()
            }
        case "network.send":
            let id = try text(args, "id")
            guard let connection = connections[id] else { throw Self.inputFailure("invalid_handle", field: "id",
                accepted: "a live network.connect or network.accept id from this ability", detail: "This ability does not own that connection.") }
            let data = try Self.data(args)
            try await sendBytes(data, to: connection, onActivity: onActivity)
            return .object(["bytes": .int(Int64(data.count))])
        case "network.close":
            let id = try text(args, "id")
            if let connection = connections.removeValue(forKey: id) {
                connection.cancel()
                hosts[id] = nil; forget(id)
            } else if !closeListener(id) {
                throw Self.inputFailure("invalid_handle", field: "id",
                    accepted: "a live connection or listener id from this ability", detail: "This ability does not own that network handle.")
            }
            return .object(["id": .string(id)])
        default: throw Self.inputFailure("unknown_network_primitive", field: "operation", accepted: "network.connect, listen, accept, send, receive or close")
        }
    }

    @discardableResult
    private func closeListener(_ id: String) -> Bool {
        guard let listener = listeners.removeValue(forKey: id) else { return false }
        listener.socket.cancel()
        for case .accepted(let key) in inbox[id] ?? [] {
            connections.removeValue(forKey: key)?.cancel()
            forget(key)
        }
        hosts[id] = nil; forget(id)
        return true
    }

    func sendBytes(_ data: Data, to connection: NWConnection, context: NWConnection.ContentContext = .defaultMessage,
                           onActivity: (@Sendable () -> Void)?) async throws {
        try await networkReply(onActivity: onActivity, cancel: { connection.cancel() }) { (done: AsyncThrowingStream<Void, Error>.Continuation) in
            connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { error in
                if let error { done.finish(throwing: error) } else { done.yield(()); done.finish() }
            })
        }
    }

    private func incoming(_ connection: NWConnection, listener id: String) {
        guard !closed, listeners[id] != nil, connections.count + runStreams.count < Self.maxConnections,
              (inbox[id] ?? []).count < OwnedProgramRunner.actionLimit else { connection.cancel(); return }
        let key = UUID().uuidString
        connections[key] = connection
        arrive(id, .accepted(key))
    }

    private func ready(_ id: String, onActivity: (@Sendable () -> Void)?) async throws {
        guard let connection = connections[id] else { throw CancellationError() }
        do {
            try await startConnection(connection, onActivity: onActivity)
        } catch {
            connections.removeValue(forKey: id)?.cancel()
            fetchConnections.remove(id)
            throw error
        }
    }

    func startConnection(_ connection: NWConnection, streamID: String? = nil, onActivity: (@Sendable () -> Void)?) async throws {
        try await networkReply(onActivity: onActivity, cancel: { connection.cancel() }) { (done: AsyncThrowingStream<Void, Error>.Continuation) in
            connection.stateUpdateHandler = { state in
                if case .ready = state { done.yield(()); done.finish() }
                if case .waiting(let error) = state { done.finish(throwing: error) }
                if case .failed(let error) = state { done.finish(throwing: error) }
                if case .cancelled = state { done.finish(throwing: CancellationError()) }
            }
            if let streamID {
                streamConnections.withLock {
                    if $0?[streamID] != nil { connection.start(queue: self.queue) }
                    else { done.finish(throwing: CancellationError()) }
                }
            } else {
                connection.start(queue: self.queue)
            }
        }
    }

    func networkReply<T: Sendable>(onActivity: (@Sendable () -> Void)?, cancel: @escaping @Sendable () -> Void,
                                  start: (AsyncThrowingStream<T, Error>.Continuation) -> Void) async throws -> T {
        let stream = AsyncThrowingStream<T, Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
        try Task.checkCancellation()
        start(stream.continuation)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            var iterator = stream.stream.makeAsyncIterator()
            guard let value = try await iterator.next() else { throw CancellationError() }
            onActivity?()
            return value
        } onCancel: { stream.continuation.finish(throwing: CancellationError()); cancel() }
    }

    static func tcpParameters(host: String, secure: Bool, websocket: Bool = false) -> NWParameters {
        guard secure || websocket else { return .tcp }
        let tcp = NWProtocolTCP.Options()
        if websocket { tcp.connectionTimeout = 15 }
        let tls = secure ? NWProtocolTLS.Options() : nil
        if let tls {
            unsafe sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, host)
            if websocket { sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12) }
        }
        return NWParameters(tls: tls, tcp: tcp)
    }

    func checkConnectionCapacity() throws {
        guard connections.count + runStreams.count < Self.maxConnections else {
            throw SenseFailure(code: "connection_limit", message: "This ability already holds eight network connections. Close one before opening another.")
        }
    }
}
