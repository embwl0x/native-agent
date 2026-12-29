import Darwin
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import Network
import MacNerves
import CryptoKit
// Blueprint: | `ToolPrimitiveBroker+HTTPWire.swift` | HTTP, upgrade and event framing |

extension ToolPrimitiveBroker {
    private static let headLimit = 16_384
    private static let headerEnd = Data("\r\n\r\n".utf8)
    private static let lineEnd = Data("\r\n".utf8)

    struct HTTPHead: Sendable {
        let status: Int
        let headers: [String: String]

        init?(_ bytes: Data, length: Int) {
            let lines = String(decoding: bytes.prefix(length - 4), as: UTF8.self).components(separatedBy: "\r\n")
            guard let statusLine = lines.first else { return nil }
            let status = statusLine.split(separator: " ", maxSplits: 2)
            guard status.count >= 2, status[0] == "HTTP/1.1" || status[0] == "HTTP/1.0", status[1].count == 3,
                  let code = Int(status[1]), (100...599).contains(code) else { return nil }
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let delimiter = line.firstIndex(of: ":") else { return nil }
                let key = String(line[..<delimiter]).lowercased()
                let value = line[line.index(after: delimiter)...].trimmingCharacters(in: .whitespaces)
                guard ToolPrimitiveBroker.token(key), value.utf8.allSatisfy({ $0 == 9 || $0 >= 32 && $0 != 127 }) else { return nil }
                if let previous = headers[key] { headers[key] = previous + ", " + value } else { headers[key] = value }
            }
            self.status = code; self.headers = headers
        }

        func tokens(_ field: String) -> [String] {
            (headers[field] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        }
    }

    struct SocketUpgrade: Sendable {
        let request: Data
        let accept: String
        let protocols: [String]

        init(_ request: URLRequest, protocols: [String]) throws {
            let url = request.url!
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            let host = ToolPrimitiveBroker.hostName(url)
            let named = host.contains(":") ? "[\(host)]" : host
            let authority = url.port.map { "\(named):\($0)" } ?? named
            let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
            let target = path + (components.percentEncodedQuery.map { "?" + $0 } ?? "")
            var random = SystemRandomNumberGenerator()
            let key = Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &random) }).base64EncodedString()
            var rows = ["GET \(target) HTTP/1.1", "Host: \(authority)", "Upgrade: websocket", "Connection: Upgrade",
                        "Sec-WebSocket-Key: \(key)", "Sec-WebSocket-Version: 13"]
            if !protocols.isEmpty { rows.append("Sec-WebSocket-Protocol: " + protocols.joined(separator: ", ")) }
            for (name, value) in request.allHTTPHeaderFields ?? [:] { rows.append("\(name): \(value)") }
            let wire = Data((rows.joined(separator: "\r\n") + "\r\n\r\n").utf8)
            guard wire.count <= ToolPrimitiveBroker.headLimit else {
                throw ToolPrimitiveBroker.inputFailure("websocket_head_limit", field: "url/headers", accepted: "an upgrade request head of at most 16 KiB")
            }
            let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
            self.request = wire; self.accept = Data(digest).base64EncodedString(); self.protocols = protocols
        }

        func accepted(_ head: HTTPHead) -> Bool {
            head.status == 101 && head.tokens("upgrade") == ["websocket"] && head.tokens("connection").contains("upgrade")
                && head.headers["sec-websocket-accept"] == accept && head.headers["sec-websocket-extensions"] == nil
                && (head.headers["sec-websocket-protocol"].map(protocols.contains) ?? true)
        }
    }

    final class UpgradeFramer: NWProtocolFramerImplementation {
        static let label = "NativeAgent WebSocket Upgrade"
        static let definition = NWProtocolFramer.Definition(implementation: UpgradeFramer.self)
        private let upgrade: SocketUpgrade?

        init(framer: NWProtocolFramer.Instance) { upgrade = framer.options["upgrade"] as? SocketUpgrade }

        func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult {
            guard let upgrade else { framer.markFailed(error: .posix(.EPROTO)); return .willMarkReady }
            framer.writeOutput(data: upgrade.request)
            return .willMarkReady
        }

        func handleInput(framer: NWProtocolFramer.Instance) -> Int {
            guard let upgrade else { framer.markFailed(error: .posix(.EPROTO)); return 0 }
            var next = 1, accepted = false, failed = false
            _ = unsafe framer.parseInput(minimumIncompleteLength: 1, maximumLength: ToolPrimitiveBroker.headLimit) { buffer, complete in
                guard let buffer = unsafe buffer else { failed = complete; return 0 }
                let data = unsafe Data(buffer)
                if let end = data.range(of: ToolPrimitiveBroker.headerEnd) {
                    let length = end.upperBound - data.startIndex
                    accepted = HTTPHead(data, length: length).map(upgrade.accepted) == true
                    failed = !accepted
                    return length
                }
                next = data.count + 1
                failed = complete || data.count == ToolPrimitiveBroker.headLimit
                return 0
            }
            if failed { framer.markFailed(error: .posix(.EPROTO)) }
            if accepted {
                framer.passThroughInput(); framer.passThroughOutput(); framer.markReady()
            }
            return accepted || failed ? 0 : next
        }

        func handleOutput(framer: NWProtocolFramer.Instance, message: NWProtocolFramer.Message, messageLength: Int, isComplete: Bool) {
            do { try framer.writeOutputNoCopy(length: messageLength) } catch { framer.markFailed(error: .posix(.EIO)) }
        }
        func wakeup(framer: NWProtocolFramer.Instance) {}
        func stop(framer: NWProtocolFramer.Instance) -> Bool { true }
        func cleanup(framer: NWProtocolFramer.Instance) {}
    }

    func readHead(_ connection: NWConnection, onActivity: (@Sendable () -> Void)?) async throws -> (HTTPHead, Data, Bool) {
        var received = Data(), eof = false, interim = 0
        while true {
            if let marker = received.range(of: Self.headerEnd) {
                let length = marker.upperBound - received.startIndex
                guard length <= Self.headLimit, let head = HTTPHead(received, length: length) else { break }
                if head.status >= 200 { return (head, received.dropFirst(length), eof) }
                guard head.status != 101 else { throw Self.upgradeUnsupported }
                guard interim < 8 else { break }
                interim += 1
                received.removeFirst(length)
                continue
            }
            guard !eof, received.count < Self.headLimit else { break }
            guard case .bytes(let chunk, _, let done) = try await receive(connection, maximum: Self.headLimit, onActivity: onActivity) else {
                throw CancellationError()
            }
            received.append(chunk); eof = done
        }
        if eof, received.isEmpty {
            if interim > 0 { throw Self.upgradeUnsupported }
            throw SenseFailure(code: "http_response_empty", message: "Fetch received no HTTP response. Check that the endpoint serves HTTP.")
        }
        throw SenseFailure(code: "http_response_incomplete", message: "Fetch did not receive a valid bounded final HTTP response head.")
    }

    private static var upgradeUnsupported: SenseFailure {
        .init(code: "http_upgrade_unsupported", message: "Fetch requires a final HTTP response. Use network primitives for an upgraded protocol.")
    }

    func collectResponse(_ head: HTTPHead, bytes: Data, eof: Bool, method: String?, binary: Bool, connection: NWConnection,
                                 onActivity: (@Sendable () -> Void)?) async throws -> JSONValue {
        var data = Data()
        if method != "HEAD", head.status != 204, head.status != 304 {
            let body = try HTTPBody(head: head, bytes: bytes, eof: eof)
            while true {
                if let piece = try body.take() {
                    guard piece.count <= Self.byteLimit - data.count else { throw Self.readbackLimit }
                    data.append(piece)
                } else if body.done {
                    break
                } else {
                    guard case .bytes(let chunk, _, let eof) = try await receive(connection, maximum: Self.headLimit, onActivity: onActivity) else {
                        throw CancellationError()
                    }
                    body.append(chunk, eof: eof)
                }
            }
            if binary { data = try cleanBinary(data, limit: Self.byteLimit) }
        }
        return try Parts.fetchReply(status: head.status, headers: head.headers, data: data, binary: binary, name: { redactor.name($0) }) { redactor($0) }
    }

    final class HTTPBody {
        enum Framing { case eof, fixed(Int), chunkSize, chunk(Int), chunkEnd, trailers, done }
        private var wire: Data
        private var eof: Bool
        private var framing: Framing
        private static var lengthMismatch: SenseFailure {
            .init(code: "http_body_length_mismatch", message: "Fetch body length does not match Content-Length.")
        }
        private static var invalidChunk: SenseFailure { .init(code: "http_chunk_invalid", message: "Fetch received an invalid or truncated chunk.") }
        private static var incompleteChunk: SenseFailure { .init(code: "http_chunk_incomplete", message: "The chunk must end with CRLF.") }
        private static var invalidTrailers: SenseFailure {
            .init(code: "http_trailers_incomplete", message: "Fetch received incomplete or oversized HTTP trailers.")
        }
        var done: Bool { if case .done = framing { true } else { false } }

        init(head: HTTPHead, bytes: Data, eof: Bool) throws {
            self.wire = bytes; self.eof = eof
            if head.headers["transfer-encoding"] != nil {
                guard head.tokens("transfer-encoding") == ["chunked"], head.headers["content-length"] == nil else {
                    throw SenseFailure(code: "http_body_framing", message: "Fetch received unsupported or conflicting HTTP body framing.")
                }
                framing = .chunkSize
            } else if let length = head.headers["content-length"] {
                guard !length.isEmpty, length.utf8.allSatisfy({ (48...57).contains($0) }), let count = Int(length) else { throw Self.lengthMismatch }
                framing = .fixed(count)
            } else { framing = .eof }
        }

        func append(_ chunk: Data, eof: Bool) {
            if wire.isEmpty { wire = chunk } else { wire.append(chunk) }
            self.eof = eof
        }

        func take() throws -> Data? {
            while true {
                switch framing {
                case .done: return nil
                case .eof:
                    if eof { framing = .done }
                    return wire.isEmpty ? nil : remove(wire.count)
                case .fixed(let remaining), .chunk(let remaining):
                    let chunk: Bool = if case .chunk = framing { true } else { false }
                    if remaining == 0 {
                        guard chunk || wire.isEmpty else { throw Self.lengthMismatch }
                        framing = chunk ? .chunkEnd : .done
                        continue
                    }
                    let count = min(remaining, wire.count)
                    if count == 0 { if eof { throw chunk ? Self.invalidChunk : Self.lengthMismatch }; return nil }
                    framing = chunk ? .chunk(remaining - count) : .fixed(remaining - count)
                    return remove(count)
                case .chunkEnd:
                    guard wire.count >= 2 else { if eof { throw Self.incompleteChunk }; return nil }
                    guard wire.starts(with: ToolPrimitiveBroker.lineEnd) else { throw Self.incompleteChunk }
                    wire.removeFirst(2); framing = .chunkSize
                case .chunkSize:
                    guard let end = wire.range(of: ToolPrimitiveBroker.lineEnd) else {
                        if eof || wire.count > ToolPrimitiveBroker.headLimit { throw Self.invalidChunk }; return nil
                    }
                    let line = remove(end.upperBound - wire.startIndex)
                    guard line.count <= ToolPrimitiveBroker.headLimit else { throw Self.invalidChunk }
                    var size = line.dropLast(2)
                    if let delimiter = size.firstIndex(of: 59) {
                        size = size[..<delimiter]
                        while size.last == 32 || size.last == 9 { size = size.dropLast() }
                    }
                    guard !size.isEmpty, size.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                          let count = Int(String(decoding: size, as: UTF8.self), radix: 16) else { throw Self.invalidChunk }
                    framing = count == 0 ? .trailers : .chunk(count)
                case .trailers:
                    if wire.starts(with: ToolPrimitiveBroker.lineEnd) { framing = .done; continue }
                    if let end = wire.range(of: ToolPrimitiveBroker.headerEnd) {
                        guard end.upperBound - wire.startIndex <= ToolPrimitiveBroker.headLimit else { throw Self.invalidTrailers }
                        framing = .done; continue
                    }
                    if eof || wire.count > ToolPrimitiveBroker.headLimit { throw Self.invalidTrailers }
                    return nil
                }
            }
        }

        private func remove(_ count: Int) -> Data {
            let data = wire.prefix(count)
            wire.removeFirst(count)
            return data
        }
    }

    struct ServerEventFrames {
        let limit: Int
        var lines = Data()
        private var first = true, skipLF = false
        private var eventSize = 0
        private var data: [String] = []
        private var name = "", lastID = ""
        private var retry: Int64?

        init(limit: Int) { self.limit = limit }

        mutating func next() throws -> (name: String, id: String, retry: Int64?, data: String)? {
            while true {
                if skipLF, let byte = lines.first {
                    if byte == 10 { lines.removeFirst() }
                    skipLF = false
                }
                guard let end = lines.firstIndex(where: { $0 == 10 || $0 == 13 }) else {
                    guard eventSize + lines.count <= limit else { throw ToolPrimitiveBroker.readbackLimit }
                    return nil
                }
                var line = String(decoding: lines[..<end], as: UTF8.self)
                skipLF = lines[end] == 13
                let length = end - lines.startIndex + 1
                lines.removeFirst(length)
                eventSize += length
                guard eventSize <= limit else { throw ToolPrimitiveBroker.readbackLimit }
                if first { first = false; if line.hasPrefix("\u{FEFF}") { line.removeFirst() } }
                if line.isEmpty {
                    let type = name.isEmpty ? "message" : name
                    defer { name = ""; data.removeAll(keepingCapacity: true); eventSize = 0 }
                    if data.isEmpty { continue }
                    return (type, lastID, retry, data.joined(separator: "\n"))
                }
                let delimiter = line.firstIndex(of: ":") ?? line.endIndex
                let field = line[..<delimiter]
                var value = delimiter == line.endIndex ? "" : String(line[line.index(after: delimiter)...])
                if value.first == " " { value.removeFirst() }
                switch field {
                case "data": data.append(value)
                case "event": name = value
                case "id" where !value.utf8.contains(0): lastID = value
                case "retry" where !value.isEmpty && value.utf8.allSatisfy({ (48...57).contains($0) }):
                    if let milliseconds = Int64(value) { retry = milliseconds }
                default: break
                }
            }
        }
    }

    static func credentialFrames(_ text: String) throws -> [JSONValue] {
        let bytes = Data(text.utf8)
        if let value = try? JSONValue.parse(bytes) { return [value] }
        var frames = ServerEventFrames(limit: bytes.count + 2)
        frames.lines = bytes
        frames.lines.append(contentsOf: "\n\n".utf8)
        var values: [JSONValue] = []
        while let event = try frames.next() {
            if let value = try? JSONValue.parse(Data(event.data.utf8)) { values.append(value) }
        }
        return values
    }

    final class ServerEvents {
        let body: HTTPBody
        var total = 0
        var transportBytes: Int
        var redacting = SecretStream()
        var frames = ServerEventFrames(limit: 262_144)
        var limited = false, flushed = false

        init(head: HTTPHead, bytes: Data, eof: Bool) throws {
            body = try HTTPBody(head: head, bytes: bytes, eof: eof)
            transportBytes = bytes.count
        }
    }

    func nextEvent(_ events: ServerEvents, connection: NWConnection, onActivity: (@Sendable () -> Void)?) async throws -> JSONValue {
        let limit = 16 * 1024 * 1024
        while true {
            try Task.checkCancellation()
            if let event = try events.frames.next() {
                return .object(["done": .bool(false), "event": .string(redactor(event.name)), "id": .string(redactor(event.id)),
                                "retry_ms": event.retry.map(JSONValue.int) ?? .null, "data": .string(redactor(event.data))])
            }
            if events.limited { return .object(["done": .bool(true), "reason": .string("byte_limit")]) }
            if let bytes = try events.body.take() {
                let count = min(bytes.count, limit - events.total)
                events.total += count
                events.limited = events.total == limit
                events.frames.lines.append(events.redacting.characters(bytes.prefix(count), end: false, redactor))
            } else if events.body.done {
                if events.flushed { return .object(["done": .bool(true), "reason": .string("eof")]) }
                events.flushed = true
                events.frames.lines.append(events.redacting.characters(Data(), end: true, redactor))
            } else {
                guard case .bytes(let chunk, _, let eof) = try await receive(connection, maximum: Self.headLimit, onActivity: onActivity) else {
                    throw CancellationError()
                }
                events.transportBytes += chunk.count
                if events.transportBytes > 2 * limit { events.limited = true; continue }
                events.body.append(chunk, eof: eof)
            }
        }
    }
}
