import Synchronization
import Foundation
import SenseCore
import NativeAgentShared
import CoreFoundation
import Network
import ProviderRouting
import MacNerves
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentContactRoutes.swift` | Authenticated contact routing, shared HTTP wait and retained task admission. |

private final class AgentContactHTTPWait: Sendable {
    private let state = Mutex((worker: Optional<Task<Void, Never>>.none, cancelled: false))

    func start(_ operation: @escaping @Sendable () async -> Void) {
        state.withLock { state in
            guard !state.cancelled, state.worker == nil else { return }
            state.worker = Task {
                defer { self.state.withLock { $0.worker = nil } }
                guard !Task.isCancelled else { return }
                await operation()
            }
        }
    }

    func cancel() {
        state.withLock { $0.cancelled = true; $0.worker?.cancel() }
    }
}

public struct AgentContactRoutes: Sendable {
    private let token: @Sendable () -> String
    let port: @Sendable () -> UInt16
    let tasks: @Sendable () -> AgentContactTasks
    private let receiveGrok: @Sendable (GrokReplyInput, AgentBridgePrincipal, URL) async throws -> Void

    public init(token: @escaping @Sendable () -> String,
                port: @escaping @Sendable () -> UInt16,
                tasks: @escaping @Sendable () -> AgentContactTasks,
                receiveGrok: @escaping @Sendable (GrokReplyInput, AgentBridgePrincipal, URL) async throws -> Void) {
        self.token = token
        self.port = port
        self.tasks = tasks
        self.receiveGrok = receiveGrok
    }

    static let contactPaths: Set<String> = ["/agent/grok-reply", "/agent/mcp", "/.well-known/agent-card.json", "/a2a", "/agent/card", "/agent/reply",
        "/agent/message"]
    public static func isContactPath(_ path: String) -> Bool {
        contactPaths.contains(path) || path.hasPrefix("/a2a/")
    }

    public static func admit(headers: [String: String], liveToken: String,
                             dataRoot: URL) throws -> (BridgeAuthDecision, AgentBridgePrincipal) {
        guard !liveToken.isEmpty else { return (.serverStopping, .anonymous) }
        let principal = try AgentBridgePrincipal.resolve(headers: headers, dataRoot: dataRoot)
        let decision: BridgeAuthDecision = !AgentBridgePrincipal.claimsIdentity(headers: headers) && principal.peerID != nil
            ? .authorized : BridgeCore.authorize(authorizationHeader: headers["authorization"], liveToken: liveToken)
        return (decision, principal)
    }

    public func route(conn: NWConnection, method: String, path: String,
                      headers: [String: String], body: Data, dataRoot: URL) -> Bool {
        guard Self.isContactPath(path) else {
            return false
        }
        let admission: BridgeAuthDecision
        let principal: AgentBridgePrincipal
        do { (admission, principal) = try Self.admit(headers: headers, liveToken: token(), dataRoot: dataRoot) }
        catch {
            nativeLog("Agent contact identity store could not be read: %@", error.localizedDescription)
            BridgeCore.writeJSON(conn, status: 503, obj: ["error": "contact_identity_unavailable",
                "detail": "The saved contacts could not be read. Repair agents/peers.json before using the bridge."])
            return true
        }
        switch admission {
        case .serverStopping:
            BridgeCore.writeJSON(conn, status: 503, obj: ["error": "server_stopping"])
            return true
        case .unauthorized:
            BridgeCore.writeJSON(conn, status: 401, obj: ["error": "unauthorized"])
            return true
        case .authorized:
            break
        }
        return routeContact(conn: conn, method: method, path: path, headers: headers, body: body, principal: principal, dataRoot: dataRoot)
    }

    private func routeContact(conn: NWConnection, method: String, path: String, headers: [String: String], body: Data,
                              principal: AgentBridgePrincipal, dataRoot: URL) -> Bool {
        if principal.peerID == nil {
            BridgeCore.writeJSON(conn, status: 401, obj: ["error": "unauthorized"])
            return true
        }
        if let peerID = principal.peerID { AgentPeerStore(dataRoot: dataRoot).recordProof(peerID: peerID, inbound: true) }

        let isGrok = principal.replyOnly
        if path == "/agent/grok-reply" || (isGrok && path != "/agent/mcp") {
            guard isGrok, path == "/agent/grok-reply", method == "POST", body.count <= GrokReplyInput.maximumBytes else {
                BridgeCore.writeJSON(conn, status: 403, obj: ["error": "reply_scope_only"])
                return true
            }
            Task {
                do {
                    try await receiveGrok(GrokReplyInput.parse(body), principal, dataRoot)
                    BridgeCore.writeJSON(conn, status: 200, obj: ["status": "answered"])
                } catch {
                    BridgeCore.writeJSON(conn, status: 409, obj: ["error": "unknown_expired_or_already_answered_message"])
                }
            }
            return true
        }

        if path == "/a2a/notifications" {
            guard method == "POST", body.count <= 256 * 1024 else {
                Self.writeA2AJSON(conn, status: 400, object: ["error": "Invalid notification request"])
                return true
            }
            Task {
                do {
                    let value = try JSONDecoder().decode(JSONValue.self, from: body)
                    try await AgentA2APushReceiver.shared.receive(value: value, peerID: principal.id)
                    Self.writeA2AJSON(conn, status: 200, object: [:])
                } catch {
                    Self.writeA2AJSON(conn, status: 400, object: ["error": "Invalid A2A notification"])
                }
            }
            return true
        }
        if path.hasPrefix("/a2a/") {
            Self.request(conn) {
                let endpoint = AgentContactA2AEndpoint(tasks: self.tasks(), port: port())
                let response = await endpoint.handleREST(method: method, target: path, body: body,
                        principal: principal, version: headers["a2a-version"])
                guard !Task.isCancelled else { response.failed(); return }
                switch response {
                case .json(let status, let value, let onSent, let onFailed):
                    Self.writeA2AJSON(conn, status: status, object: value, onSent: { Task { await onSent?() } }, onFailed: onFailed)
                case .stream(let events, let metadata, let onSent, let unfinished, let settle):
                    AgentContactSSE.write(conn, id: "rest", events: events, version: "1.0", rest: true,
                        metadata: metadata, onSent: onSent, unfinished: unfinished, settle: settle)
                }
            }
            return true
        }

        switch path {
        case "/agent/mcp":
            routeMCP(conn: conn, method: method, headers: headers, body: body, principal: principal, dataRoot: dataRoot)
        case "/.well-known/agent-card.json":
            guard method == "GET" else {
                BridgeCore.writeJSON(conn, status: 405, obj: ["error": "method_not_allowed"])
                return true
            }
            let cardVersion = headers["a2a-version"]?.hasPrefix("0.3") == true ? "0.3" : "1.0"
            BridgeCore.writeJSON(conn, status: 200, obj: NativeAgentA2AWire.card(port: port(), version: cardVersion))
        case "/a2a":
            guard method == "POST" else {
                BridgeCore.writeJSON(conn, status: 405, obj: ["error": "method_not_allowed"])
                return true
            }
            Self.request(conn) {
                let response = await AgentContactA2AEndpoint(tasks: self.tasks(), port: port())
                    .handle(try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed]), byteCount: body.count, principal: principal,
                        version: headers["a2a-version"])
                guard !Task.isCancelled else { response.failed(); return }
                switch response {
                case .json(let object, let onSent, let onFailed):
                    BridgeCore.writeJSON(conn, status: 200, obj: object, onSent: { Task { await onSent?() } }, onFailed: onFailed)
                case .stream(let id, let events, let version, let metadata, let onSent, let unfinished, let settle):
                    AgentContactSSE.write(conn, id: id, events: events, version: version,
                        metadata: metadata, onSent: onSent, unfinished: unfinished, settle: settle)
                }
            }
        case "/agent/card":
            guard method == "GET" else {
                BridgeCore.writeJSON(conn, status: 405, obj: ["error": "method_not_allowed"])
                return true
            }
            BridgeCore.writeJSON(conn, status: 200, obj: Self.agentPeerCard())
        case "/agent/reply":
            guard method == "POST" else {
                BridgeCore.writeJSON(conn, status: 405, obj: ["error": "method_not_allowed"])
                return true
            }
            guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let requestID = json["request_id"] as? String,
                  let sessionID = json["session_id"] as? String else {
                BridgeCore.writeJSON(conn, status: 400, obj: ["error": "request_id_and_session_id_required"])
                return true
            }
            guard (json["offset"] == nil || Self.peerInteger(json["offset"]) != nil),
                  (json["max_chars"] == nil || Self.peerInteger(json["max_chars"]) != nil) else {
                BridgeCore.writeJSON(conn, status: 400, obj: ["error": "invalid_pagination"])
                return true
            }
            Task {
                let tasks = self.tasks()
                do {
                    let held = try AgentContactHeldResponse(principal: principal, dataRoot: dataRoot, via: "/agent/reply", reading: requestID)
                    let result = await peerReplyReceipt(requestID: requestID, sessionID: sessionID,
                        offset: Self.peerInteger(json["offset"]) ?? 0, maxChars: Self.peerInteger(json["max_chars"]) ?? 8000,
                        held: held, principal: principal, tasks: tasks)
                    let fetched = Self.fetched(result.receipt, task: result.task, tasks: tasks)
                    BridgeCore.writeJSON(conn, status: result.receipt["status"] as? String == "invalid_request" ? 400 : 200,
                        obj: held.adding(to: result.receipt), onSent: { fetched?(); held.settle(true) }, onFailed: { held.settle(false) })
                } catch {
                    BridgeCore.writeJSON(conn, status: 503, obj: AgentContactHeldResponse.failure(error, dataRoot: dataRoot))
                }
            }
        case "/agent/message":
            guard method == "POST" else {
                BridgeCore.writeJSON(conn, status: 405, obj: ["error": "method_not_allowed"])
                return true
            }
            let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            do {
                let held = try AgentContactHeldResponse(principal: principal, dataRoot: dataRoot, via: "/agent/message", reading: json?["request_id"] as? String)
                handleContactMessage(conn: conn, json: json, tasks: self.tasks(),
                    peer: peerTurnContext(principal: principal, protocolName: "agent-message", requestBody: body), held: held)
            } catch {
                BridgeCore.writeJSON(conn, status: 503, obj: AgentContactHeldResponse.failure(error, dataRoot: dataRoot))
            }
        default:
            return false
        }
        return true
    }

    static func request(_ conn: NWConnection, operation: @escaping @Sendable () async -> Void) {
        let wait = AgentContactHTTPWait()
        let previous = conn.stateUpdateHandler
        conn.stateUpdateHandler = { state in
            previous?(state)
            switch state {
            case .failed, .cancelled: wait.cancel()
            default: break
            }
        }
        switch conn.state {
        case .failed, .cancelled: wait.cancel()
        default: break
        }
        wait.start(operation)
    }

    typealias PeerTurnContext = ClaudeBridgeMessageRuntime.PeerTurnContext

    func peerTurnContext(principal: AgentBridgePrincipal, protocolName: String,
                                 requestBody: Data) -> PeerTurnContext {
        PeerTurnContext(
                        principal: principal,
            protocolName: protocolName,
            bodyDigest: SHA256Hex.of(requestBody)
        )
    }

    static func agentPeerCard() -> [String: Any] {
        ["protocol": "nativeagent-bridge", "version": "1.0", "name": "NativeAgent",
         "authentication": ["scheme": "bearer", "required": true],
         "message": ["method": "POST", "path": "/agent/message", "text_field": "text", "session_field": "sessionId",
                     "request_field": "request_id", "delivery": "durable_enqueue", "omitted_session": "contact_conversation"],
         "reply": ["method": "POST", "path": "/agent/reply", "request_field": "request_id", "session_field": "session_id", "prose": "whole"],
         "authorship": "agent", "surface": "agent-bridge"]
    }

    func handleContactMessage(conn: NWConnection, json: [String: Any]?,
                              tasks: AgentContactTasks, peer: PeerTurnContext, held initial: AgentContactHeldResponse?,
                              mcp: (naming: (conversation: String, name: String)?, reportedThread: UUID?,
                                    wait: (seconds: Int, progressToken: NativeAgentMCPWire.ID?),
                                    project: NativeAgentMCPWire.MessageProjection)? = nil) {
        func reply(_ status: Int, _ object: [String: Any], carrying held: AgentContactHeldResponse?, task: AgentContactTask? = nil) {
            let response = mcp?.project(status, object, held?.mcp ?? ([], 0)) ?? held?.adding(to: object) ?? object
            let carriedHeld = mcp == nil || response["error"] == nil
            let fields: [String: Any]? = mcp == nil ? object : NativeAgentMCPWire.replyFields(response)
            let fetched = fields.flatMap { Self.fetched($0, task: task, tasks: tasks) }
            BridgeCore.writeJSON(conn, status: mcp == nil ? status : 200,
                obj: response, onSent: { fetched?(); held?.settle(carriedHeld) }, onFailed: { held?.settle(false) })
        }
        guard let json,
              ClaudeBridgeMessageRuntime.validGenericAgentMessage(json), let text = json["text"] as? String else {
            reply(400, ["status": "rejected", "detail": "The message is invalid. Work: nothing ran."], carrying: initial); return
        }
        let principal = peer.principal
        let requested = json["sessionId"] as? String
        let protocolSession = peer.protocolName == "mcp"
        let prefix = AgentBridgePrincipal.genericAgentSessionPrefix(owner: principal.id)
        let stored = protocolSession ? requested.map { prefix + $0 }
            : ClaudeBridgeMessageRuntime.genericAgentSessionID(requested: requested, owner: principal.id)
        guard let stored, stored.hasPrefix(prefix) else {
            reply(403, ["status": "rejected", "detail": "This conversation belongs to another contact. Work: nothing ran."], carrying: initial); return
        }
        let context = String(stored.dropFirst(prefix.count))
        let requestedSession = protocolSession ? context : stored
        let request = json["request_id"] as? String ?? UUID().uuidString
        var message = NativeAgentA2AWire.Send(rpcID: request, context: context, request: request,
            clientMessageID: request, parts: [.text(text)])
        message.replyTo = json["reply_to"] as? String
        let send = message
        Task {
            do {
                let task = try await tasks.send(send, principal: principal, digest: peer.bodyDigest, protocolName: peer.protocolName,
                    naming: mcp?.naming, reportedThread: mcp?.reportedThread)
                let session = protocolSession ? task.context : prefix + task.context
                let held: AgentContactHeldResponse?
                var issue: String?
                if let naming = mcp?.naming {
                    do {
                        held = try AgentContactHeldResponse(principal: principal, dataRoot: tasks.dataRoot,
                            via: "agent_message", conversation: naming.conversation, reading: request)
                    } catch {
                        held = nil
                        issue = NativeAgentSecretRedactor.redactText(error.localizedDescription)
                    }
                } else { held = initial }
                var ack = ["status": "ok", "ack": "enqueued", "requestId": request,
                           "sessionId": session, "task_id": task.id]
                ack["held_error"] = issue
                if let answered = task.answeredHeldSend {
                    ack["status"] = "completed"
                    ack["ack"] = "completed"
                    ack["reply_to"] = answered
                    ack["detail"] = HeldSends.answeredNote(answered)
                    reply(200, ack, carrying: held)
                    return
                }
                if let mcp, mcp.wait.seconds > 0, !task.state.terminal {
                    await Self.writeWaitedReply(conn: conn, ack: ack, held: held, taskID: task.id, requestID: request,
                        sessionID: session, owner: principal.id, tasks: tasks, wait: mcp.wait, project: mcp.project)
                    return
                }
                var receipt: [String: Any] = ack
                receipt.merge(Self.contactReply(task, requestID: request, sessionID: session, offset: 0, maxChars: 8000,
                    door: protocolSession ? "agent_reply" : "/agent/reply", held: held)) { _, result in result }
                reply(200, receipt, carrying: held, task: task)
            } catch {
                reply(409, ["status": "rejected", "requestId": request, "sessionId": requestedSession,
                    "detail": (error as? AgentContactFailure)?.message ?? "The message could not be accepted. Work: outcome unknown."], carrying: initial)
            }
        }
    }

}

extension AgentContactRoutes {

    static func writeA2AJSON(_ connection: NWConnection, status: Int, object: [String: Any], onSent: (@Sendable () -> Void)? = nil,
                             onFailed: (@Sendable () -> Void)? = nil) {
        guard let body = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            onFailed?(); connection.cancel(); return
        }
        let reason = status == 200 ? "OK" : (status == 404 ? "Not Found" : (status == 500 ? "Internal Server Error" : "Bad Request"))
        var bytes = Data("""
            HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/a2a+json\r\nCache-Control: no-store\r\nContent-Length: \
            \(body.count)\r\nConnection: close\r\n\r\n
            """.utf8)
        bytes.append(body)
        connection.send(content: bytes, completion: .contentProcessed { error in
            if error == nil { onSent?() } else { onFailed?() }
            connection.cancel()
        })
    }
}
