import Darwin
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import Network
import ProviderRouting
import MacNerves
import Synchronization
// Blueprint: | `ToolPrimitiveBroker+Streams.swift` | WebSocket and SSE lifecycle |

extension ToolPrimitiveBroker {
    private static let messageLimit = 1_048_576

    final class RunStream {
        enum Kind { case websocket, events }
        let kind: Kind
        let run: StreamRun
        var busy = false
        var secretHost: String?
        var events: ServerEvents?

        init(_ kind: Kind, run: StreamRun) { self.kind = kind; self.run = run }
    }

    static func streamTimeout(_ operation: String, _ args: [String: JSONValue]) throws -> Double? {
        guard streamOpenOperations.contains(operation) || ["network.websocket.receive", "fetch.sse.next"].contains(operation) else { return nil }
        guard let value = args["timeout_ms"] else { return operation == "network.websocket.receive" ? 10 : 15 }
        guard case .int(let milliseconds) = value else {
            throw inputFailure("invalid_timeout", field: "timeout_ms", accepted: "integer milliseconds (clamped to 50–60000)")
        }
        return Double(max(50, min(60_000, milliseconds))) / 1000
    }

    static func token(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0)
            || (97...122).contains($0) || "!#$%&'*+-.^_`|~".utf8.contains($0) }
    }

    static func websocketRequest(_ args: [String: JSONValue]) throws -> URLRequest {
        guard let raw = args["url"]?.stringValue, var components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(), ["ws", "wss"].contains(scheme),
              args["method"] == nil, ["body", "body_base64", "multipart", "connector"].allSatisfy({ args[$0] == nil }) else {
            throw inputFailure("invalid_websocket_url", field: "url", accepted: "ws or wss URL without credentials or fragment; no body, method or connector")
        }
        components.scheme = scheme == "wss" ? "https" : "http"
        guard let url = components.url, let host = url.host(percentEncoded: false), Keyring.host(host) != nil,
              url.port.map({ (1...65535).contains($0) }) != false else {
            throw inputFailure("invalid_websocket_url", field: "url", accepted: "a fixed host and valid port")
        }
        let headers = args["headers"]?.stringFields ?? [:]
        let keys = headers.keys.map { $0.lowercased() }
        let reserved: Set<String> = ["host", "connection", "upgrade", "content-length", "transfer-encoding",
            "sec-websocket-key", "sec-websocket-version", "sec-websocket-extensions", "sec-websocket-protocol"]
        guard Set(keys).count == keys.count, Set(keys).isDisjoint(with: reserved), headers.keys.allSatisfy(token),
              headers.values.allSatisfy({ $0.utf8.allSatisfy { $0 == 9 || $0 >= 32 && $0 < 127 } }) else {
            throw inputFailure("invalid_websocket_headers", field: "headers", accepted: "distinct HTTP header names and values; omit upgrade and framing headers")
        }
        var http = args
        http["url"] = .string(url.absoluteString)
        return try Parts.fetchRequest(http)
    }

    static func hostName(_ url: URL) -> String {
        let host = url.host(percentEncoded: false) ?? ""
        return host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
    }

    static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme?.lowercased() == rhs.scheme?.lowercased() && hostName(lhs).lowercased() == hostName(rhs).lowercased()
            && (lhs.port ?? (lhs.scheme?.lowercased() == "https" ? 443 : 80)) == (rhs.port ?? (rhs.scheme?.lowercased() == "https" ? 443 : 80))
    }

    private static func socketProtocols(_ args: [String: JSONValue]) throws -> [String] {
        guard let field = args["subprotocols"] else { return [] }
        let offered = JSONValue.stringArray(field)
        guard case .array(let rows) = field, rows.count == offered.count, Set(offered).count == offered.count,
              offered.allSatisfy(token), offered.joined(separator: ", ").utf8.count <= 4096 else {
            throw inputFailure("invalid_websocket_subprotocols", field: "subprotocols", accepted: "distinct HTTP tokens, at most 4096 bytes")
        }
        return offered
    }

    func checkStream(_ operation: String, args: [String: JSONValue], run: StreamRun, fixtureOwnsStream: Bool) throws {
        _ = try Self.streamTimeout(operation, args)
        guard streamConnections.withLock({ $0 != nil }), run.active.withLock({ $0 }) else { throw CancellationError() }
        switch operation {
        case "network.websocket.open":
            let url = try Self.destination(args, websocket: true)
            try requireReach(NetworkAddress.loopback(Self.hostName(url)) ? .networkLocalhost : .networkPublic, operation: operation, fullNetwork: true)
            _ = try Self.socketProtocols(args)
        case "fetch.sse.open":
            guard ["body_base64", "multipart", "response_encoding"].allSatisfy({ args[$0] == nil }) else {
                throw Self.inputFailure("invalid_sse_arguments", field: "arguments", accepted: "url, method?, headers?, body?, timeout_ms?; no connector or binary options")
            }
            let host = Self.hostName(try Self.destination(args))
            let reach: PartReachGrant.StaticFlag = NetworkAddress.loopback(host) ? .networkLocalhost : .networkPublic
            try requireReach(reach, operation: operation)
        default:
            let id = try text(args, "id")
            let websocket = operation.hasPrefix("network.websocket.")
            guard fixtureOwnsStream || runStreams[id].map({ $0.run === run && $0.kind == (websocket ? .websocket : .events) }) == true else {
                throw Self.inputFailure("invalid_handle", field: "id", accepted: "a live stream id from the corresponding open call in this run",
                    detail: "This run does not own that stream.")
            }
            let allowed = operation == "network.websocket.send" ? Set(["text"]) : Set<String>()
            guard Keyring.names(in: .object(args.filter { !allowed.contains($0.key) })).isEmpty else {
                throw Self.inputFailure("invalid_stream_secret", field: "arguments", accepted: "a secret placeholder only in WebSocket send text")
            }
            if operation == "network.websocket.send" { _ = try Self.socketPayload(args) }
            if operation == "network.websocket.close" { _ = try Self.socketClose(args) }
        }
    }

    private static func socketPayload(_ args: [String: JSONValue]) throws -> (NWProtocolWebSocket.Opcode, Data) {
        if let text = args["text"]?.stringValue, args["base64"] == nil, text.utf8.count <= messageLimit { return (.text, Data(text.utf8)) }
        if args["text"] == nil, let text = args["base64"]?.stringValue, text.utf8.count <= 1_398_104,
           let data = Data(base64Encoded: text), data.count <= messageLimit { return (.binary, data) }
        throw inputFailure("invalid_websocket_message", field: "text/base64", accepted: "exactly one text or base64 message, at most 1 MiB decoded")
    }

    private static func socketClose(_ args: [String: JSONValue]) throws -> (NWProtocolWebSocket.CloseCode, Data) {
        let raw = args["code"] ?? .int(1000), reason = args["reason"] ?? .string("")
        guard case .int(let code) = raw, [1000, 1001, 1002, 1003, 1007, 1008, 1009, 1010, 1011].contains(code) || (3000...4999).contains(code),
              case .string(let text) = reason, text.utf8.count <= 123 else {
            throw inputFailure("invalid_websocket_close", field: "code/reason", accepted: "a valid outgoing close code and a UTF-8 reason of at most 123 bytes")
        }
        return (try NWProtocolWebSocket.CloseCode(rawValue: UInt16(code)), Data(text.utf8))
    }

    func observeStreams() {
        guard !closed, streamObserver == nil else { return }
        let path = AbilityStore(dataRoot: dataRoot).root.appendingPathComponent(abilityID).path
        streamObserver = NotificationCenter.default.observeSynchronously(for: AbilityStore.DidChange.self) { [weak self] change in
            if change.path == path { self?.invalidateStreams() }
        }
    }

    nonisolated func invalidateStreams() {
        streamConnections.withLock { connections in
            connections?.values.forEach { $0.connection.cancel() }
            connections = nil
        }
    }

    nonisolated func cancelStreams(_ run: StreamRun) {
        run.active.withLock { active in
            active = false
            streamConnections.withLock { connections in
                let ids = connections?.compactMap { $0.value.run === run ? $0.key : nil } ?? []
                for id in ids { connections?.removeValue(forKey: id)?.connection.cancel() }
            }
        }
    }

    func stopObservingStreams() {
        if let streamObserver { NotificationCenter.default.removeObserver(streamObserver) }
        streamObserver = nil
    }

    func endStream(_ id: String) {
        guard runStreams.removeValue(forKey: id) != nil else { return }
        streamConnections.withLock {
            if let connection = $0?.removeValue(forKey: id)?.connection { connection.cancel() }
        }
    }

    func stream(_ operation: String, args: [String: JSONValue], run: StreamRun, opening: String?, budget: OperationWaitBudget,
                        execution: OwnedProgramExecution) async throws -> JSONValue {
        try Task.checkCancellation()
        guard !closed, streamConnections.withLock({ $0 != nil }), run.active.withLock({ $0 }), !budget.expired else { throw budget.cancellationError }
        if let opening {
            let host = Self.hostName(try Self.destination(args, websocket: operation == "network.websocket.open")).lowercased()
            let sent = try await Keyring.values(Keyring.names(in: .object(args.filter { ["url", "headers", "body"].contains($0.key) })), to: .host(host))
            var fetchRecord: String?
            var credentialRejection: JSONValue?
            var rejectionCheckpoint: URL?
            let outcome: Result<JSONValue, Error>
            do {
                var answer = try await openStream(operation, args: args, run: run, id: opening, budget: budget,
                    execution: execution, fetchRecord: &fetchRecord)
                if Parts.fields(answer)["status"] == .int(401), !sent.isEmpty {
                    credentialRejection = answer
                    if let fetchRecord { try checkpointFetchRejection(answer, id: fetchRecord, checkpoint: &rejectionCheckpoint) }
                    if !Task.isCancelled, !budget.expired, run.active.withLock({ $0 }), streamConnections.withLock({ $0 != nil }),
                       try await Keyring.renewed(sent, to: .host(host)) {
                        answer = try await openStream(operation, args: args, run: run, id: opening, budget: budget,
                            execution: execution, fetchRecord: &fetchRecord)
                    } else { credentialRejection = nil }
                }
                outcome = .success(answer)
            } catch { outcome = .failure(error) }
            let value: JSONValue
            if let fetchRecord {
                let rejection = credentialRejection
                let checkpoint = rejectionCheckpoint
                value = try await settle {
                    try await self.settleFetch(outcome, id: fetchRecord, keepsRecord: true,
                        credentialRejection: rejection, rejectionCheckpoint: checkpoint).get()
                }
            } else { value = try outcome.get() }
            try Task.checkCancellation()
            let live = Parts.fields(value)["id"] == .string(opening)
            guard !budget.expired, run.active.withLock({ $0 }),
                  streamConnections.withLock({ $0 != nil && (!live || $0?[opening] != nil) }) else { throw budget.cancellationError }
            return value
        }
        let onActivity = execution.onActivity
        let id = try text(args, "id")
        guard let stream = runStreams[id], stream.run === run, let connection = streamConnections.withLock({ $0?[id]?.connection }) else {
            throw SenseFailure(code: "stream_ended", message: "This run no longer owns that stream.")
        }
        guard !stream.busy else { throw SenseFailure(code: "busy", message: "This stream already has a call in progress.") }
        stream.busy = true
        defer { stream.busy = false }
        do {
            switch operation {
            case "fetch.sse.close":
                endStream(id)
                return .object(["id": .string(id), "closed": .bool(true)])
            case "fetch.sse.next":
                guard let events = stream.events else { throw CancellationError() }
                let value = try await nextEvent(events, connection: connection, onActivity: onActivity)
                if value.objectValue?["done"] == .bool(true) {
                    endStream(id)
                    return value
                }
                return Self.networkReadback(value)
            case "network.websocket.send":
                var given = args
                if !Keyring.names(in: .object(args)).isEmpty {
                    guard let host = stream.secretHost else {
                        throw denied("A secret needs established TLS or admitted loopback.",
                            "Use a wss or admitted loopback WebSocket before sending a secret.", code: "secret_requires_tls")
                    }
                    given = try await inserting(args, ["text"], to: .host(host))
                    try Task.checkCancellation()
                    guard streamConnections.withLock({ $0?[id] != nil }), !budget.expired else { throw budget.cancellationError }
                }
                let (opcode, payload) = try Self.socketPayload(given)
                try await sendSocket(payload, metadata: .init(opcode: opcode), connection: connection, onActivity: onActivity)
                return .object(["bytes": .int(Int64(payload.count))])
            case "network.websocket.close":
                let (code, reason) = try Self.socketClose(args)
                let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
                metadata.closeCode = code
                try await sendSocket(reason, metadata: metadata, connection: connection, onActivity: onActivity)
                endStream(id)
                return .object(["id": .string(id), "closed": .bool(true)])
            default:
                let value = try await receiveSocket(connection, onActivity: onActivity)
                if value.objectValue?["closed"] == .bool(true) { endStream(id) }
                return Self.networkReadback(value)
            }
        } catch {
            endStream(id)
            throw error
        }
    }

    private func openStream(_ operation: String, args: [String: JSONValue], run: StreamRun, id: String, budget: OperationWaitBudget,
                            execution: OwnedProgramExecution, fetchRecord: inout String?) async throws -> JSONValue {
        let onActivity = execution.onActivity
        let socket = operation == "network.websocket.open"
        let destination = try Self.destination(args, websocket: socket), host = Self.hostName(destination).lowercased()
        var request: URLRequest
        if socket {
            request = try Self.websocketRequest(try await inserting(args, ["url", "headers"], to: .host(host)))
        } else {
            request = try Parts.fetchRequest(try await inserting(args, ["url", "headers", "body"], to: .host(host)))
            if request.value(forHTTPHeaderField: "Accept") == nil { request.setValue("text/event-stream", forHTTPHeaderField: "Accept") }
        }
        let url = request.url!
        guard Self.sameOrigin(destination, url) else {
            throw denied("The stream destination changed with its secrets inserted.", "Use a fixed scheme, host and port.",
                code: socket ? "secret_cannot_alter_host" : "permission_denied")
        }
        try Task.checkCancellation()
        guard !closed, streamObserver != nil, streamConnections.withLock({ $0 != nil }), run.active.withLock({ $0 }), !budget.expired else {
            throw budget.cancellationError
        }
        let local = NetworkAddress.loopback(host), secure = url.scheme?.lowercased() == "https"
        let pinned = try await address(host, publicOnly: !local)
        try Task.checkCancellation()
        guard !budget.expired else { throw budget.cancellationError }
        try checkConnectionCapacity()
        if !socket, runStreams.values.filter({ $0.kind == .events }).count >= 4 {
            throw SenseFailure(code: "sse_limit", message: "This ability already holds four SSE streams. Close one before opening another.")
        }
        let port = try self.port(["port": .int(Int64(url.port ?? (secure ? 443 : 80)))], zero: false)
        let parameters = Self.tcpParameters(host: host, secure: secure, websocket: socket)
        let upgrade: SocketUpgrade? = if socket { try SocketUpgrade(request, protocols: Self.socketProtocols(args)) } else { nil }
        if let upgrade {
            let options = NWProtocolFramer.Options(definition: UpgradeFramer.definition)
            options["upgrade"] = upgrade
            let websocket = NWProtocolWebSocket.Options()
            websocket.skipHandshake = true; websocket.autoReplyPing = true; websocket.maximumMessageSize = Self.messageLimit
            parameters.defaultProtocolStack.applicationProtocols = [websocket, options]
        }
        let connection = NWConnection(host: NWEndpoint.Host(pinned), port: port, using: parameters)
        let registered = run.active.withLock { active in
            guard active, !Task.isCancelled else { return false }
            return streamConnections.withLock { connections in
                guard connections != nil else { return false }
                connections?[id] = (run, connection)
                return true
            }
        }
        guard registered else { connection.cancel(); throw CancellationError() }
        let stream = RunStream(socket ? .websocket : .events, run: run)
        runStreams[id] = stream
        var keep = false
        defer { if !keep { endStream(id) } }
        do { try await startConnection(connection, streamID: id, onActivity: onActivity) }
        catch let error as NWError where socket && error == .posix(.EPROTO) {
            throw SenseFailure(code: "websocket_upgrade_failed", message: "The pinned service did not return a valid WebSocket upgrade. No redirect was followed.")
        }
        try Task.checkCancellation()
        guard streamConnections.withLock({ $0?[id] != nil }), !budget.expired else { throw budget.cancellationError }
        if socket {
            if local || secure && connection.metadata(definition: NWProtocolTLS.definition) != nil { stream.secretHost = host }
            if secure, stream.secretHost == nil { throw SenseFailure(code: "tls_missing", message: "The WebSocket did not establish TLS.") }
            keep = true
            return .object(["id": .string(id)])
        }
        if fetchRecord == nil, AuthoredToolEffects.fetchEffect(args, streaming: true).keepsRecord {
            let record = "fetch:" + id.lowercased()
            beginFetchRecord(record, execution: execution)
            fetchRecord = record
        }
        let value = try await openEvents(request, id: id, connection: connection, budget: budget, onActivity: onActivity)
        keep = stream.events != nil
        return value
    }

    private func openEvents(_ request: URLRequest, id: String, connection: NWConnection, budget: OperationWaitBudget,
                            onActivity: (@Sendable () -> Void)?) async throws -> JSONValue {
        try await sendHTTP(request, to: connection, onActivity: onActivity)
        let (head, bytes, eof) = try await readHead(connection, onActivity: onActivity)
        try Task.checkCancellation()
        guard let stream = runStreams[id], streamConnections.withLock({ $0?[id] != nil }), !budget.expired else { throw budget.cancellationError }
        let mime = head.headers["content-type"]?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
        guard (200...299).contains(head.status), head.status != 204, request.httpMethod != "HEAD", mime == "text/event-stream" else {
            return try await collectResponse(head, bytes: bytes, eof: eof, method: request.httpMethod, binary: false,
                connection: connection, onActivity: onActivity)
        }
        guard head.headers["content-encoding"] == nil || head.tokens("content-encoding") == ["identity"] else {
            throw SenseFailure(code: "sse_content_encoding", message: "SSE requires an uncompressed UTF-8 response.")
        }
        stream.events = try ServerEvents(head: head, bytes: bytes, eof: eof)
        let headers = Parts.fetchHeaders(head.headers, name: { redactor.name($0) }) { redactor($0) }
        return .object(["id": .string(id), "status": .int(Int64(head.status)), "headers": headers])
    }

    private func sendSocket(_ data: Data, metadata: NWProtocolWebSocket.Metadata, connection: NWConnection,
                            onActivity: (@Sendable () -> Void)?) async throws {
        try await sendBytes(data, to: connection, context: .init(identifier: "websocket", metadata: [metadata]), onActivity: onActivity)
    }

    private func receiveSocket(_ connection: NWConnection, onActivity: (@Sendable () -> Void)?) async throws -> JSONValue {
        var message = Data(), kind: NWProtocolWebSocket.Opcode?
        while true {
            let (piece, metadata, complete): (Data, NWProtocolWebSocket.Metadata?, Bool) = try await networkReply(onActivity: onActivity,
                cancel: { connection.cancel() }) { done in
                connection.receiveMessage { data, context, complete, error in
                    if let error { done.finish(throwing: error) }
                    else {
                        done.yield((data ?? Data(), context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata, complete))
                        done.finish()
                    }
                }
            }
            guard let metadata else {
                guard complete, kind == nil, piece.isEmpty else {
                    throw SenseFailure(code: "websocket_incomplete", message: "The WebSocket message ended incomplete.")
                }
                return .object(["type": .string("close"), "closed": .bool(true), "close_code": .int(1006), "reason": .string("")])
            }
            switch metadata.opcode {
            case .pong, .ping: continue
            case .close:
                let code = switch metadata.closeCode {
                case .protocolCode(let code): code.rawValue
                case .applicationCode(let code), .privateCode(let code): code
                @unknown default: UInt16(1006)
                }
                return .object(["type": .string("close"), "closed": .bool(true), "close_code": .int(Int64(code)),
                                "reason": .string(redactor(String(decoding: piece, as: UTF8.self)))])
            case .text, .binary:
                guard kind == nil || kind == metadata.opcode else { throw Self.invalidSocketMessage }
                kind = metadata.opcode
            case .cont:
                guard kind != nil else { throw Self.invalidSocketMessage }
            @unknown default: throw Self.invalidSocketMessage
            }
            guard piece.count <= Self.messageLimit - message.count else { throw Self.readbackLimit }
            message.append(piece)
            if !complete { continue }
            if kind == .binary {
                let safe = try cleanBinary(message, limit: Self.messageLimit)
                return .object(["type": .string("binary"), "base64": .string(safe.base64EncodedString()), "bytes": .int(Int64(safe.count)), "closed": .bool(false)])
            }
            guard let value = String(data: message, encoding: .utf8) else {
                throw SenseFailure(code: "websocket_text_invalid", message: "The WebSocket text message is not UTF-8.")
            }
            let text = redactor(value)
            guard text.utf8.count <= Self.byteLimit else { throw Self.readbackLimit }
            return .object(["type": .string("text"), "text": .string(text), "closed": .bool(false)])
        }
    }

    private static var invalidSocketMessage: SenseFailure { .init(code: "websocket_message_invalid", message: "The WebSocket message framing is invalid.") }
    static var readbackLimit: SenseFailure { .init(code: "output_limit", message: "The redacted response exceeds its readback limit.") }

    func cleanBinary(_ bytes: Data, limit: Int) throws -> Data {
        let data = redactor.whole(bytes)
        guard data.count <= limit else { throw Self.readbackLimit }
        return data
    }
}
