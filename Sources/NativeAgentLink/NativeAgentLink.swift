import Foundation
import Synchronization
import AppKit
import NativeAgentCore
import Darwin
import PersistenceCore

// Blueprint: | `NativeAgentLink.swift` | `NativeAgentLink`: authenticated bridge framing; credentials stay out of arguments, output and saved state |

private enum LinkFailure: Error {
    case invalidArguments, descriptor(String, String), bridgeAbsent, transport, response, http(Int)
    var label: String {
        switch self {
        case .invalidArguments: "invalid_arguments"
        case .bridgeAbsent: "nativeagent_not_running_nothing_sent"
        case .descriptor: "bridge_descriptor_unavailable_or_unsafe"
        case .transport: "transport_outcome_unknown"
        case .response: "invalid_or_oversized_response"
        case .http(let status): "http_\(status)_outcome_unconfirmed"
        }
    }

    @discardableResult func diagnose() -> [String: Any]? {
        let detail: String, remedy: JSONValue
        switch self {
        case .descriptor(let path, let failed):
            detail = path + ": " + failed
            remedy = .object(["kind": .string("inspect"), "instruction": .string(detail),
                "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("files.info"), "args": .object(["path": .string(path)])])])])
        case .http(401):
            guard let peer = ProcessInfo.processInfo.environment["NATIVE_AGENT_PEER_ID"], UUID(uuidString: peer) != nil else { return nil }
            detail = """
                The local connector's credential was rejected. Run nativeagent-link contacts to open Connections in this installation. \
                Choose the existing contact and Reconnect. Then check the retained request ID before sending again.
                """
            remedy = .object(["kind": .string("repair"), "open_url": .string("nativeagent://contacts"),
                              "tap": .string("Connections → existing contact → Reconnect"), "next_call": .null])
        default: return nil
        }
        let value = JSONValue.object(["detail": .string(detail), "remedy": remedy])
        guard let data = try? value.serializedData(pretty: false) else { return nil }
        FileHandle.standardError.write(data + Data([10]))
        return value.foundationObject as? [String: Any]
    }
}

private func readInput(_ fd: Int32, limit: Int, failure: LinkFailure) throws -> Data {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        let count = unsafe Darwin.read(fd, &buffer, buffer.count)
        if count == 0 { return data }
        if count < 0 && errno == EINTR { continue }
        guard count > 0, data.count + count <= limit else { throw failure }
        data.append(contentsOf: buffer.prefix(count))
    }
}

private struct BridgeDescriptor {
    let endpoint: URL
    let token: String

    static var path: String {
        ProcessInfo.processInfo.environment["NATIVE_AGENT_BRIDGE_DESCRIPTOR"]
            ?? InstallPaths.current.bridgeConfigRoot.appendingPathComponent("claude-bridge/bridge.json").path
    }

    static func load(pathOverride: String? = nil, bearer: String? = nil) throws -> Self {
        let path = pathOverride ?? Self.path
        let fd = unsafe Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { throw LinkFailure.bridgeAbsent }
            throw LinkFailure.descriptor(path, "Descriptor open failed (errno \(errno)); the file must not be a symlink.")
        }
        defer { Darwin.close(fd) }
        var info = stat()
        guard unsafe fstat(fd, &info) == 0 else { throw LinkFailure.descriptor(path, "Descriptor fstat failed (errno \(errno)).") }
        guard info.st_uid == getuid() else { throw LinkFailure.descriptor(path, "Descriptor owner must be the current uid.") }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw LinkFailure.descriptor(path, "Descriptor must be a regular file.") }
        guard info.st_mode & 0o077 == 0 else { throw LinkFailure.descriptor(path, "Descriptor permissions must exclude group and other access (0600).") }
        guard info.st_size > 0, info.st_size <= 65_536 else { throw LinkFailure.descriptor(path, "Descriptor size must be 1...65536 bytes.") }
        let data = try readInput(fd, limit: 65_536, failure: .descriptor(path, "Descriptor read failed or exceeded 65536 bytes."))
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let address = object["url"] as? String,
              var url = URLComponents(string: address), url.scheme == "http",
              ["127.0.0.1", "::1", "[::1]"].contains(url.host ?? ""),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/",
              let port = url.port, (1...65535).contains(port)
        else { throw LinkFailure.descriptor(path,
            "Descriptor JSON url must be an exact loopback HTTP origin with a valid port and no credentials, path, query or fragment.") }
        url.path = "/agent/mcp"
        guard let endpoint = url.url else { throw LinkFailure.descriptor(path, "Descriptor url could not form the MCP endpoint.") }
        let environment = ProcessInfo.processInfo.environment
        if let bearer { return Self(endpoint: endpoint, token: bearer) }
        func identity(_ name: String) -> String? {
            guard let raw = environment[name]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty, raw.utf8.count <= 8192,
                  raw.unicodeScalars.allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7e })
            else { return nil }
            return raw
        }
        let peerID = identity("NATIVE_AGENT_PEER_ID")
        let peerSecret = identity("NATIVE_AGENT_PEER_SECRET")
        if (environment["NATIVE_AGENT_PEER_ID"] != nil || environment["NATIVE_AGENT_PEER_SECRET"] != nil),
           peerID == nil || peerSecret == nil {
            throw LinkFailure.descriptor(path, """
                Connector identity is incomplete or invalid. Repair NATIVE_AGENT_PEER_ID and NATIVE_AGENT_PEER_SECRET together with agent.connect; the shared \
                bearer was not used.
                """)
        }
        if peerID != nil, let peerSecret {
            return Self(endpoint: endpoint, token: peerSecret)
        }
        guard let token = object["token"] as? String, !token.isEmpty, token.utf8.count <= 8192,
              !token.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw LinkFailure.descriptor(path,
            "Descriptor token is missing or invalid; regenerate it through the bridge owner. No credential value was logged.") }
        return Self(endpoint: endpoint, token: token)
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum BridgeHTTP {
    static func initialize(descriptor: BridgeDescriptor) async throws {
        let id = UUID().uuidString
        let payload: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": "initialize",
            "params": ["protocolVersion": "2025-11-25", "capabilities": [String: String](),
                       "clientInfo": ["name": "nativeagent-link", "version": "1.0"]]]
        guard let response = try await post(payload, descriptor: descriptor),
              response["jsonrpc"] as? String == "2.0", response["id"] as? String == id,
              response["error"] == nil, let result = response["result"] as? [String: Any],
              result["protocolVersion"] as? String == "2025-11-25" else { throw LinkFailure.response }
        guard try await post(["jsonrpc": "2.0", "method": "notifications/initialized"], descriptor: descriptor) == nil
        else { throw LinkFailure.response }
    }

    static func post(_ payload: [String: Any], descriptor: BridgeDescriptor, caller: ContactCaller? = nil, initialized: String? = nil,
                     forward: (@Sendable ([String: Any]) -> Void)? = nil) async throws -> [String: Any]? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 330
        configuration.timeoutIntervalForResource = 330
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: descriptor.endpoint)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.setValue("Bearer \(descriptor.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("2025-11-25", forHTTPHeaderField: "MCP-Protocol-Version")
        request.setValue("1", forHTTPHeaderField: "X-NativeAgent-Relay-SSE")
        if let initialized { request.setValue(initialized, forHTTPHeaderField: ContactCaller.sessionHeader) }
        if let caller { request.setValue(caller.headerValue, forHTTPHeaderField: ContactCaller.header) }
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do { (bytes, response) = try await session.bytes(for: request) }
        catch let error as URLError where error.code == .cannotConnectToHost { throw LinkFailure.bridgeAbsent }
        catch { throw LinkFailure.transport }
        guard let http = response as? HTTPURLResponse else { throw LinkFailure.response }
        guard (200...299).contains(http.statusCode) else { throw LinkFailure.http(http.statusCode) }
        if http.statusCode == 202 { return nil }
        func clean(_ object: [String: Any]) -> [String: Any]? {
            scrub(object, token: descriptor.token) as? [String: Any]
        }
        if http.mimeType == "text/event-stream" {
            var parser = SSEEventParser()
            do {
                for try await byte in bytes {
                    guard let event = try parser.consume(byte: byte, maximumBytes: BridgeCore.mcpResponseFrameByteCap) else { continue }
                    guard event.payload.count <= BridgeCore.mcpResponseByteCap else { throw LinkFailure.response }
                    guard let object = try? JSONSerialization.jsonObject(with: event.payload) as? [String: Any],
                          let message = clean(object) else { continue }
                    if message["method"] != nil { forward?(message) } else { return message }
                }
            } catch let failure as LinkFailure { throw failure }
            catch is CocoaError { throw LinkFailure.response }
            catch { throw LinkFailure.transport }
            throw LinkFailure.response
        }
        guard http.mimeType == "application/json", http.expectedContentLength <= Int64(BridgeCore.mcpResponseByteCap) else {
            throw LinkFailure.response
        }
        var data = Data()
        do {
            for try await byte in bytes {
                guard data.count < BridgeCore.mcpResponseByteCap else { throw LinkFailure.response }
                data.append(byte)
            }
        } catch let failure as LinkFailure { throw failure }
        catch { throw LinkFailure.transport }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LinkFailure.response
        }
        return clean(object)
    }

    private static func scrub(_ value: Any, token: String) -> Any {
        if let text = value as? String { return text.replacingOccurrences(of: token, with: "[redacted]") }
        if let values = value as? [Any] { return values.map { scrub($0, token: token) } }
        if let object = value as? [String: Any] {
            return object.reduce(into: [String: Any]()) { output, entry in
                output[entry.key.replacingOccurrences(of: token, with: "[redacted]")] = scrub(entry.value, token: token)
            }
        }
        return value
    }
}

@main
private struct NativeAgentLink {
    static let usage = """
    nativeagent-link message <text> [--session id] [--request id] [--contact id]
    nativeagent-link reply --session id --request id [--offset n] [--artifact id] [--contact id]
    nativeagent-link reply --contact id < reply.json
    nativeagent-link mcp
    nativeagent-link contacts

    Connects to the running NativeAgent on this Mac. Message returns when
    queued. Keep session_id and request_id and use reply to read the answer.
    Never automatically resend an uncertain message. The mcp command relays
    newline-delimited MCP JSON-RPC over stdio; configure it as an MCP server command.
    """

    private static let outputLock = Mutex(())

    static func output(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(10)
        outputLock.withLock { _ in FileHandle.standardOutput.write(data) }
    }

    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--help"] || args == ["-h"] { print(usage); return }
        if args == ["mcp"] { await relay(); return }
        if args == ["contacts"] {
            let app = Bundle.main.executableURL?.resolvingSymlinksInPath()
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            guard let app, app.pathExtension == "app", let url = URL(string: "nativeagent://contacts") else {
                output(["error": "Run the helper inside the installed NativeAgent.app."]); Darwin.exit(1)
            }
            do {
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())
                output(["status": "open_requested"])
            } catch { output(["error": error.localizedDescription]); Darwin.exit(1) }
            return
        }
        if args.count == 3, args[0] == "reply", args[1] == "--contact" {
            await submitReply(peer: args[2]); return
        }
        var recovery: [String: Any] = [:]
        do {
            guard let operation = args.first, ["message", "reply"].contains(operation) else {
                throw LinkFailure.invalidArguments
            }
            var remaining = args.dropFirst()
            var arguments: [String: Any] = [:]
            if operation == "message" {
                guard let text = remaining.first, BridgeCore.validMCPMessage(text),
                      !text.hasPrefix("--") else { throw LinkFailure.invalidArguments }
                arguments["text"] = text
                remaining.removeFirst()
            }
            var seen = Set<String>()
            var contact: String?
            while !remaining.isEmpty {
                guard remaining.count >= 2 else { throw LinkFailure.invalidArguments }
                let key = remaining.removeFirst(), value = remaining.removeFirst()
                guard seen.insert(key).inserted else { throw LinkFailure.invalidArguments }
                switch key {
                case "--session":
                    guard operation == "reply" ? BridgeCore.validReplyContext(value) : BridgeCore.validMCPSession(value) else {
                        throw LinkFailure.invalidArguments
                    }
                    arguments["session_id"] = value
                case "--request":
                    guard BridgeCore.exactUUID(value) else { throw LinkFailure.invalidArguments }
                    arguments["request_id"] = value
                case "--contact":
                    guard BridgeCore.exactUUID(value), value == value.lowercased() else { throw LinkFailure.invalidArguments }
                    contact = value
                case "--offset":
                    guard operation == "reply", let offset = Int(value) else { throw LinkFailure.invalidArguments }
                    arguments["offset"] = offset
                case "--artifact":
                    guard operation == "reply", BridgeCore.validMCPArtifact(value) else { throw LinkFailure.invalidArguments }
                    arguments["artifact_id"] = value
                default: throw LinkFailure.invalidArguments
                }
            }
            if operation == "message" {
                arguments["session_id"] = arguments["session_id"] ?? ("mcp-" + UUID().uuidString.lowercased())
                arguments["request_id"] = arguments["request_id"] ?? UUID().uuidString
            }
            guard let session = arguments["session_id"] as? String, let request = arguments["request_id"] as? String,
                  BridgeCore.mcpOffsets(artifact: arguments["artifact_id"] != nil).contains(arguments["offset"] as? Int ?? 0) else {
                throw LinkFailure.invalidArguments
            }
            let read = operation == "reply" ? args
                : ["reply", "--session", session, "--request", request] + (contact.map { ["--contact", $0] } ?? [])
            recovery = ["session_id": session, "request_id": request, "read_with": ["command": "nativeagent-link", "arguments": read]]
            let descriptor: BridgeDescriptor
            if let contact {
                let credential = try GrokLinkCredential.read(peer: contact)
                descriptor = try BridgeDescriptor.load(pathOverride: credential.descriptorPath, bearer: credential.replyToken)
            } else {
                descriptor = try BridgeDescriptor.load()
            }
            try await BridgeHTTP.initialize(descriptor: descriptor)
            let rpcID = UUID().uuidString
            let payload: [String: Any] = ["jsonrpc": "2.0", "id": rpcID, "method": "tools/call",
                "params": ["name": "agent_\(operation)", "arguments": arguments]]
            guard let response = try await BridgeHTTP.post(payload, descriptor: descriptor),
                  response["jsonrpc"] as? String == "2.0",
                  response["id"] as? String == rpcID else { throw LinkFailure.response }
            if let error = response["error"] {
                recovery["error"] = error
                recovery["automatically_resent"] = false
                output(recovery)
                Darwin.exit(1)
            }
            guard let result = response["result"] as? [String: Any] else { throw LinkFailure.response }
            if result["isError"] as? Bool == true {
                recovery["result"] = result
                recovery["automatically_resent"] = false
                output(recovery)
                Darwin.exit(1)
            }
            output(result)
        } catch {
            recovery["diagnostic"] = (error as? LinkFailure)?.diagnose()
            recovery["error"] = (error as? LinkFailure)?.label ?? "request_failed"
            recovery["automatically_resent"] = false
            output(recovery)
            Darwin.exit(1)
        }
    }

    static func submitReply(peer: String) async {
        do {
            guard BridgeCore.exactUUID(peer), peer == peer.lowercased() else { throw LinkFailure.invalidArguments }
            let data = try readInput(STDIN_FILENO, limit: GrokReplyInput.maximumBytes, failure: .invalidArguments)
            let reply = try GrokReplyInput.parse(data)
            let credential = try GrokLinkCredential.read(peer: peer)
            let local = try BridgeDescriptor.load(pathOverride: credential.descriptorPath, bearer: credential.replyToken)
            let endpoint = local.endpoint.deletingLastPathComponent().appendingPathComponent("grok-reply")
            let descriptor = BridgeDescriptor(endpoint: endpoint, token: credential.replyToken)
            let receipt = try await BridgeHTTP.post(["message_id": reply.message_id, "text": reply.text], descriptor: descriptor)
            guard receipt?["status"] as? String == "answered" else { throw LinkFailure.response }
            output(["status": "reply_received", "automatically_resent": false])
        } catch {
            (error as? LinkFailure)?.diagnose()
            output(["error": "reply_refused_or_delivery_unconfirmed", "automatically_resent": false])
            Darwin.exit(1)
        }
    }

    static func relay() async {
        let caller: ContactCaller?
        do { caller = try ContactCaller.parent() }
        catch {
            FileHandle.standardError.write(Data((error.localizedDescription
                + " This relay's calls go on in the contact's own conversation, shared with other callers that name none.\n").utf8))
            caller = nil
        }
        await withDiscardingTaskGroup { group in
            var initialized: String?
            var line = Data()
            var discarding = false
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = unsafe Darwin.read(STDIN_FILENO, &buffer, buffer.count)
                if count == 0 { return }
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return }
                var rest = buffer.prefix(count)
                while !rest.isEmpty {
                    let part = rest.prefix { $0 != 10 }
                    if !discarding && line.count + part.count > 1_048_576 {
                        output(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "MCP input exceeds limit"]])
                        discarding = true
                        line = Data()
                    }
                    if !discarding { line.append(contentsOf: part) }
                    let end = part.endIndex
                    if end == rest.endIndex { break }
                    if !discarding && !line.isEmpty {
                        let request = line
                        if request.range(of: Data("initialize".utf8)) != nil,
                           let rpc = try? JSONSerialization.jsonObject(with: request) as? [String: Any],
                           rpc["method"] as? String == "initialize" {
                            initialized = (rpc["params"] as? [String: Any]).flatMap(ContactCaller.sessionHint)
                        }
                        group.addTask { [initialized] in await relayOne(request, caller: caller, initialized: initialized) }
                    }
                    discarding = false
                    line.removeAll(keepingCapacity: true)
                    rest = rest[rest.index(after: end)...]
                }
            }
        }
    }

    private static func relayOne(_ request: Data, caller: ContactCaller?, initialized: String?) async {
        guard let payload = try? JSONSerialization.jsonObject(with: request) as? [String: Any] else {
            output(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Invalid JSON object"]])
            return
        }
        let id = payload["id"]
        do {
            let response = try await id == nil ? postToBridge(payload, caller: caller, initialized: initialized) : postWhenBridgeReturns(payload, caller: caller, initialized: initialized)
            if let id {
                guard let response, response["jsonrpc"] as? String == "2.0",
                      let responseID = response["id"] as? NSObject,
                      responseID.isEqual(id) else { throw LinkFailure.response }
                output(response)
            }
        } catch LinkFailure.bridgeAbsent {
            guard let id else { return }
            let text = "NativeAgent is not running (or restarting); nothing was sent — try again in a moment."
            output(payload["method"] as? String == "tools/call"
                ? ["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": text]], "isError": true]]
                : ["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": text]])
        } catch {
            let diagnostic = (error as? LinkFailure)?.diagnose()
            if let id {
                var failure: [String: Any] = ["code": -32000, "message": (error as? LinkFailure)?.label ?? "request_failed"]
                failure["data"] = diagnostic
                output(["jsonrpc": "2.0", "id": id,
                        "error": failure])
            }
        }
    }

    private static func postToBridge(_ payload: [String: Any], caller: ContactCaller?, initialized: String?) async throws -> [String: Any]? {
        try await BridgeHTTP.post(payload, descriptor: BridgeDescriptor.load(), caller: caller, initialized: initialized, forward: { output($0) })
    }

    private static func postWhenBridgeReturns(_ payload: [String: Any], caller: ContactCaller?, initialized: String?) async throws -> [String: Any]? {
        do { return try await postToBridge(payload, caller: caller, initialized: initialized) } catch LinkFailure.bridgeAbsent {}
        let changes = FileChangeEvents(paths: [URL(fileURLWithPath: BridgeDescriptor.path)])
        let budget: Duration = payload["method"] as? String == "initialize" ? .seconds(20) : .seconds(30)
        let deadline = Task { try? await Task.sleep(for: budget); changes.cancel() }
        defer { deadline.cancel(); changes.cancel() }
        for await _ in changes.stream {
            do { return try await postToBridge(payload, caller: caller, initialized: initialized) } catch LinkFailure.bridgeAbsent {}
        }
        throw LinkFailure.bridgeAbsent
    }
}
