import NativeAgentShared
import Foundation
import Darwin
import Network
import Security
// Blueprint: | `BridgeCore.swift` | MCP input limits, HTTP framing, loopback and bearer admission and response transport |

public enum BridgeAuthDecision: Equatable {
    case authorized
    case serverStopping
    case unauthorized
}

public protocol BridgeHTTPServer: AnyObject, Sendable {
    func route(conn: NWConnection, method: String, path: String, headers: [String: String], body: Data)
    func received(conn: NWConnection, method: String, path: String, headers: [String: String], body: Data)
}

public extension BridgeHTTPServer {
    func received(conn: NWConnection, method: String, path: String, headers: [String: String], body: Data) {
        route(conn: conn, method: method, path: path, headers: headers, body: body)
    }
}

public enum BridgeCore {
    public static let headerByteCap = 65_536
    public static let mcpResponseByteCap = 1_048_576
    public static let mcpResponseFrameByteCap = mcpResponseByteCap + 32
    public static let mcpArtifactChunkByteCap = 65_536
    public static let mcpMessageByteCap = 64_000
    public static let mcpProseOffsetLimit = 1_048_576

    public static func validMCPMessage(_ text: String) -> Bool {
        text.utf8.count <= mcpMessageByteCap && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static func exactUUID(_ value: String) -> Bool {
        UUID(uuidString: value)?.uuidString.lowercased() == value.lowercased()
    }

    public static func validMCPSession(_ value: String) -> Bool {
        guard value.hasPrefix("mcp-"), value.utf8.count == 40 || value.utf8.count == 65,
              exactUUID(String(value.dropFirst(4).prefix(36))) else { return false }
        return value.utf8.count == 40 || (value.dropFirst(40).first == "-" && value.suffix(24).allSatisfy { $0.isASCII && $0.isHexDigit })
    }

    public static func validReplyContext(_ value: String) -> Bool {
        value.utf8.count <= 128 && NativeAgentChatSessionID.normalizedPathComponent(value) == value
    }

    public static func validMCPArtifact(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public static func mcpOffsets(artifact: Bool) -> ClosedRange<Int> {
        0...(artifact ? Int.max : mcpProseOffsetLimit)
    }


    public static func endpointIsLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint else { return true }
        let value = "\(host)".lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return value == "localhost"
            || value == "127.0.0.1"
            || value == "::1"
            || value.hasPrefix("::1%")
    }


    public static func generateToken() -> String? {
        var bytes = [UInt8](repeating: 0, count: 24)
        guard unsafe SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return nil
        }
        return Data(bytes).base64URLEncodedString()
    }


    public static func authorize(authorizationHeader: String?, liveToken: String) -> BridgeAuthDecision {
        guard !liveToken.isEmpty else { return .serverStopping }
        let auth = authorizationHeader ?? ""
        return SecretComparison.equal(auth, "Bearer \(liveToken)") ? .authorized : .unauthorized
    }


    public static func parseRequestHead(_ data: Data) -> (method: String, path: String, headers: [String: String])? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let firstLine = lines.first else { return nil }
        let parts = firstLine.components(separatedBy: " ")
        guard parts.count >= 2 else { return nil }
        let method = parts[0]
        let barePath = parts[1].components(separatedBy: "?").first ?? parts[1]
        let path = barePath.hasPrefix("/a2a/") ? parts[1] : barePath

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let k = String(line[..<colon]).lowercased()
                let v = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }
        return (method, path, headers)
    }

    public static func parseContentLength(_ headers: [String: String], maxBytes: Int) -> Int? {
        guard let raw = headers["content-length"], !raw.isEmpty else { return 0 }
        guard let length = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              length >= 0,
              length <= maxBytes
        else {
            return nil
        }
        return length
    }

    public static func readRequest<Server: BridgeHTTPServer>(
        _ conn: NWConnection,
        buffered: Data,
        maxBodyBytes: Int,
        server: Server
    ) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1_048_576) { [weak server] data, _, isComplete, error in
            guard let server else { return }
            if error != nil { conn.cancel(); return }
            var buf = buffered
            if let d = data { buf.append(d) }

            guard let headerEnd = buf.range(of: Data("\r\n\r\n".utf8)) else {
                if buf.count > headerByteCap { conn.cancel(); return }
                if isComplete {
                    conn.cancel()
                } else {
                    readRequest(conn, buffered: buf, maxBodyBytes: maxBodyBytes, server: server)
                }
                return
            }

            guard headerEnd.lowerBound <= headerByteCap else { conn.cancel(); return }

            let headerData = buf.subdata(in: 0..<headerEnd.lowerBound)
            guard let (method, path, headers) = parseRequestHead(headerData) else { conn.cancel(); return }

            guard let contentLength = parseContentLength(headers, maxBytes: maxBodyBytes) else {
                writeJSON(conn, status: 413, obj: ["error": "invalid_content_length"])
                return
            }
            let bodyStart = headerEnd.upperBound
            let bodyAlready = buf.subdata(in: bodyStart..<buf.count)

            if bodyAlready.count >= contentLength {
                let body = Data(bodyAlready.prefix(contentLength))
                server.received(conn: conn, method: method, path: path, headers: headers, body: body)
            } else {
                guard !isComplete else { conn.cancel(); return }
                readBody(conn, have: bodyAlready, need: contentLength, method: method, path: path, headers: headers, server: server)
            }
        }
    }

    public static func readBody<Server: BridgeHTTPServer>(
        _ conn: NWConnection,
        have: Data,
        need: Int,
        method: String,
        path: String,
        headers: [String: String],
        server: Server
    ) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: max(1, need - have.count)) { [weak server] data, _, isComplete, error in
            guard let server else { return }
            if error != nil { conn.cancel(); return }
            var acc = have
            if let d = data { acc.append(d) }
            if acc.count >= need {
                let body = Data(acc.prefix(need))
                server.received(conn: conn, method: method, path: path, headers: headers, body: body)
            } else if isComplete {
                conn.cancel()
            } else {
                readBody(conn, have: acc, need: need, method: method, path: path, headers: headers, server: server)
            }
        }
    }


    public static func statusText(for status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 202: return "Accepted"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 408: return "Request Timeout"
        case 409: return "Conflict"
        case 413: return "Payload Too Large"
        case 429: return "Too Many Requests"
        case 501: return "Not Implemented"
        case 503: return "Service Unavailable"
        case 504: return "Gateway Timeout"
        default:  return "Internal Server Error"
        }
    }

    public static func writeJSON(_ conn: NWConnection, status: Int, obj: [String: Any], onSent: (@Sendable () -> Void)? = nil,
                                 onFailed: (@Sendable () -> Void)? = nil) {
        let data: Data
        let serialized: Bool
        if JSONSerialization.isValidJSONObject(obj),
           let d = try? JSONSerialization.data(withJSONObject: obj) {
            data = d
            serialized = true
        } else {
            data = Data("{\"error\":\"serialization_failed\"}".utf8)
            serialized = false
        }
        let header = """
            HTTP/1.1 \(status) \(statusText(for: status))\r\nContent-Type: application/json\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n
            """
        var resp = Data(header.utf8)
        resp.append(data)
        conn.send(content: resp, completion: .contentProcessed { error in
            if error == nil, serialized { onSent?() } else { onFailed?() }
            conn.cancel()
        })
    }
}
