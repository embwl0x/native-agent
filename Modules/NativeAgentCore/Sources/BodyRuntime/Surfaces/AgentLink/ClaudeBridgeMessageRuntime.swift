import Foundation
import Synchronization
import MacNerves
import MindCore
import Darwin
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ClaudeBridgeMessageRuntime.swift` | Claude bridge reply waits and settlement through accepted turn exit. |

public protocol ClaudeBridgeMessagePort: Sendable {
    var dataRoot: URL { get }
    func activeSessionID(dataRoot: URL) throws -> String?
    func activePersona(dataRoot: URL) async throws -> String?
    func chatClient() -> TurnRunner
    func completionSender(dataRoot: URL) -> any AgentBridgeCompletionSending
    func publishChatTurnCompleted(sessionID: String?) async
}

public final class ClaudeBridgeMessageRuntime: Sendable {
    public typealias Response = @Sendable (Int, [String: Any], @escaping @Sendable (Bool) -> Void) -> Void
    private typealias PreparedResponse = @Sendable (Int, [String: Any]) -> Void
    private let port: any ClaudeBridgeMessagePort
    private let tasks: AgentContactTasks
    private let eventPublisher: @Sendable (String, [String: Any]) -> Void
    private let chat = Mutex<TurnRunner?>(nil)


    public init(port: any ClaudeBridgeMessagePort, tasks: AgentContactTasks,
                eventPublisher: @escaping @Sendable (String, [String: Any]) -> Void) {
        self.port = port
        self.tasks = tasks
        self.eventPublisher = eventPublisher
    }

    private func chatClient() -> TurnRunner {
        chat.withLock { cachedChatClient in
            if let cachedChatClient { return cachedChatClient }
            let client = port.chatClient()
            cachedChatClient = client
            return client
        }
    }

    public struct PeerTurnContext: Sendable {
        public let principal: AgentBridgePrincipal
        public let protocolName: String
        public let bodyDigest: String

        public init(principal: AgentBridgePrincipal, protocolName: String, bodyDigest: String) {
            self.principal = principal
            self.protocolName = protocolName
            self.bodyDigest = bodyDigest
        }
    }

    public static func validGenericAgentMessage(_ json: [String: Any]) -> Bool {
        guard Set(json.keys).isSubset(of: ["text", "sessionId", "request_id", "reply_to"]),
              let text = json["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= 64000 else { return false }
        if let raw = json["sessionId"] {
            guard let session = raw as? String, genericAgentSessionID(requested: session) != nil else { return false }
        }
        for key in ["request_id", "reply_to"] {
            if let raw = json[key] { guard let id = raw as? String, UUID(uuidString: id) != nil else { return false } }
        }
        return true
    }

    public static func genericAgentSessionID(requested: String?, owner: String? = nil) -> String? {
        let prefix = owner.map { AgentBridgePrincipal.genericAgentSessionPrefix(owner: $0) }
        guard let requested else {
            return (prefix ?? "") + (owner.map { "mcp-" + $0 } ?? UUID().uuidString.lowercased())
        }
        guard requested.utf8.count <= 128,
              NativeAgentChatSessionID.normalizedPathComponent(requested) == requested else { return nil }
        if let prefix, !requested.hasPrefix(prefix) { return nil }
        return requested
    }

    public func handleMessage(response sendResponse: @escaping Response, body: Data, defaultSender: String, principal: AgentBridgePrincipal) {
        let dataRoot = port.dataRoot
        @Sendable func response(_ status: Int, _ object: [String: Any]) {
            do {
                let request = object["requestId"] as? String
                let held = try AgentContactHeldResponse(principal: principal, dataRoot: dataRoot,
                    via: "/" + defaultSender + "/message", reading: request)
                var object = object
                if let request, let session = object["sessionId"] as? String, let task = object["task_id"] as? String,
                   object["turn"] as? String != "suppressed",
                   object["execution_terminal"] as? Bool == false || object["ack"] as? String == "enqueued" && object["execution_terminal"] == nil {
                    let read = AgentReplyRead(door: "/" + defaultSender + "/reply", session: session, request: request)
                    object = read.waiting(object, taskID: task, held: held)
                }
                sendResponse(status, held.adding(to: object), held.settle)
            } catch {
                sendResponse(503, AgentContactHeldResponse.failure(error, dataRoot: dataRoot), { _ in })
            }
        }
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            response(400, ["error": "invalid_json"])
            return
        }
        guard let rawText = json["text"] as? String, !rawText.isEmpty else {
            response(400, ["error": "missing_text"])
            return
        }
        let sender: String = {
            if let named = (json["sender"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               Self.scriptSenders.contains(named) {
                return named
            }
            return defaultSender
        }()
        if principal.peerID == nil, sender == defaultSender {
            response(403, ["error": "contact_identity_required", "detail": """
                The bridge bearer cannot say who is calling, so it carries no message. Send the contact's identity with it \
                (x-nativeagent-peer-id and x-nativeagent-peer-secret, from the contact's connection entry), or message through the nativeagent \
                link or /agent/message with the contact's own bearer.
                """])
            return
        }
        let identity: AgentContactIdentity
        do { identity = try AgentContactIdentity(dataRoot: dataRoot) }
        catch { response(503, ["error": "contact_identity_unavailable", "detail": error.localizedDescription]); return }
        let owner = identity.canonical("peer:" + principal.id)
        let threadOwner = owner.hasPrefix("peer:") ? String(owner.dropFirst(5)) : owner
        let requestedSessionId = json["sessionId"] as? String
        let preparedImages = Self.prepareBridgeImages(json["image_paths"] as? [String] ?? [])
        let attachments = preparedImages.attachments
        let imageSkips = preparedImages.skips
        let selectedSession: String?
        do {
            if requestedSessionId != nil { selectedSession = nil }
            else if sender == defaultSender { selectedSession = ContactThread.session(owner: threadOwner) }
            else { selectedSession = try port.activeSessionID(dataRoot: dataRoot) }
        } catch {
            response(503, ["error": "active_session_unavailable",
                "detail": "The selected chat could not be read: \(error.localizedDescription). Repair the session index before retrying."]); return
        }
        let sessionId = Self.bridgeMessageSessionID(
            requested: requestedSessionId,
            active: selectedSession
        )
        if sessionId == nil {
            response(409, [
                "error": "no_active_chat_session",
                "detail": "Create or select a chat in NativeAgent, then retry.",
            ])
            return
        }
        let claudeReplyID: String?
        do { claudeReplyID = try Self.claudeReplyID(json, owner: owner, dataRoot: dataRoot) }
        catch { response(503, ["error": "reply_identity_unavailable", "detail": error.localizedDescription]); return }
        let attribution = MessageAttribution.contact(credential: principal.peerID, via: "local bridge",
            conversationID: nil, replyTo: claudeReplyID, identity: identity)
        if let claudeReplyID, attachments.isEmpty {
            let from = principal.peerID.map { "peer:" + $0 } ?? "another agent"
            do {
                if try AgentConversationStore(dataRoot: dataRoot).offerBridgeReplyToInlineWait(
                    agent: owner, messageID: claudeReplyID, answerID: UUID().uuidString, text: rawText, from: from,
                    steeredBy: [from], attribution: attribution) {
                    response(200, ["status": "ok", "ack": "answered_inline", "messageId": claudeReplyID])
                    return
                }
            } catch {
                response(503, ["error": "reply_handoff_failed", "detail": error.localizedDescription])
                return
            }
        }
        let baseRequest: TurnRequest = {
            var request = principal.turnRequest(context: nil, plain: rawText, attachments: attachments, originID: claudeReplyID,
                attribution: attribution)
            request.sessionID = sessionId
            request.ownedSessionID = ContactThread.session(owner: threadOwner)
            request.verifiedSessionID = .some(sessionId)
            request.message = Self.withImageSkipNote(request.message, imageSkips)
            return request
        }()
        let text = baseRequest.message
        let started = Date()
        let requestID = UUID().uuidString
        eventPublisher("message_in", [
            "requestId": requestID,
            "sender": sender,
            "textLen": text.count,
            "sessionId": sessionId ?? NSNull(),
        ])
        let ackMode = (json["ackMode"] as? String)?.lowercased()
        let requestIdentity: String
        if let supplied = json["request_id"] {
            guard let value = supplied as? String, UUID(uuidString: value) != nil else {
                response(400, ["error": "invalid_request_id"]); return
            }
            requestIdentity = value
        } else { requestIdentity = requestID }
        handleRetainedMessage(response: response, door: "/" + defaultSender + "/reply", request: baseRequest, dataRoot: dataRoot, principal: principal, owner: owner,
            claudeReplyID: claudeReplyID, rawText: rawText, requestID: requestIdentity,
            started: started, digest: SHA256Hex.of(body), ackMode: ackMode)
    }

    static func bridgeMessageSessionID(requested: String?, active: String?) -> String? {
        for candidate in [requested, active] {
            guard let candidate else { continue }
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    static func messageReplyRecord(_ payload: [String: Any], requestID: String) -> [String: Any] {
        var record = payload
        record["requestId"] = requestID
        record["execution_result_class"] = ChatToolOutcome.exactResultClass(.object(["status": .string(payload["status"] as? String ?? "")])).rawValue
        record["execution_terminal"] = true
        return record
    }

    private func settleMessageReply(turn: Turn, _ resp: ChatResponse, request: TurnRequest,
        principal: AgentBridgePrincipal, owner: String, claudeReplyID: String?, replyText: String,
        requestID: String, started: Date, sessionID: String?, enqueued: Bool = false) async throws -> [String: Any] {
        let turnSession = resp.sessionId ?? sessionID
        try await Self.settleContactReply(turn: turn, resp, request: request, principal: principal, owner: owner,
            replyID: claudeReplyID, answerID: requestID, replyText: replyText, session: turnSession, client: chatClient(),
            sender: port.completionSender(dataRoot: turn.dataRoot))
        let durationMs = Int(Date().timeIntervalSince(started) * 1000)
        let reply = ChatResponse.answerOnly(resp.output, workingCommentaryCharacters: resp.workingCommentaryCharacters)
        let attachments = Self.bridgeAttachmentPayload(resp.attachments)
        let status = resp.terminalState?.rawValue ?? "incomplete"
        var result = Self.messageReplyRecord(["status": status,
            "sessionId": (enqueued ? turnSession : resp.sessionId) ?? NSNull(),
            "model": resp.model, "runId": resp.runId, "durationMs": durationMs,
            "reply": reply, "attachments": attachments], requestID: requestID)
        if enqueued { result["ack"] = "enqueued" }
        var event: [String: Any] = ["requestId": requestID, "sessionId": (enqueued ? turnSession : resp.sessionId) ?? NSNull(),
            "model": resp.model, "runId": resp.runId, "replyLen": reply.count,
            "attachmentCount": attachments.count, "durationMs": durationMs, "status": status]
        if enqueued { event["ack"] = "enqueued" }
        eventPublisher("message_out", event)
        return result
    }

    private func handleRetainedMessage(response: @escaping PreparedResponse, door: String, request unresolved: TurnRequest, dataRoot: URL,
        principal: AgentBridgePrincipal, owner: String, claudeReplyID: String?, rawText: String,
        requestID: String, started: Date, digest: String, ackMode: String?) {
        guard let session = unresolved.sessionID,
              NativeAgentChatSessionID.normalizedPathComponent(session) == session else {
            response(409, ["error": "missing_reply_session", "detail": "An exact conversation is required; no work was admitted."])
            return
        }
        let prefix = AgentBridgePrincipal.genericAgentSessionPrefix(owner: principal.id)
        let context = session.hasPrefix(prefix) ? String(session.dropFirst(prefix.count)) : session
        let taskID = "na3.\(context).\(requestID)"
        let enqueuedMode = ackMode == "enqueue" || ackMode == "enqueue_only"
        let runTurn = ackMode != "enqueue_only"
        let latch = ClaudeBridgeRuntime.WorkLatch()
        let client = chatClient()
        let tasks = self.tasks
        Task.detached(priority: .userInitiated) { [self] in
            let request: TurnRequest
            do {
                var resolved = unresolved
                resolved.persona = try await self.port.activePersona(dataRoot: dataRoot)
                request = resolved
            } catch {
                response(503, ["error": "active_persona_unavailable",
                    "detail": "The selected persona could not be read: \(error.localizedDescription). Repair the persona selection before retrying."])
                return
            }
            let binding = AgentContactBridgeInput(principal: principal, persona: request.persona,
                ownedSessionID: request.ownedSessionID, originID: claudeReplyID)
            do {
                let accepted = try await tasks.sendBridge(context: context, request: requestID, principal: principal,
                    digest: digest, binding: binding, onSettled: { await self.port.publishChatTurnCompleted(sessionID: session) }) { bindRun in
                    var prepared = request
                    var produced: ChatResponse?
                    do {
                        try await bindRun(session, requestID)
                        prepared.pinnedRunID = requestID
                        prepared.replyRoute = ChatToolSessionContext.ReplyRoute(surface: "caller-result",
                            destinationId: principal.id, threadId: context, correlationId: requestID)
                        var ingress = prepared.turn(dataRoot: dataRoot)
                        let enqueued = try await client.enqueueUserMessage(message: prepared.message, sessionId: prepared.sessionID,
                            persona: prepared.persona, surface: prepared.surface, attachments: prepared.attachments,
                            mechanicalRow: runTurn ? nil : .transportNotice, awaitingConsumption: runTurn, turn: ingress)
                        self.eventPublisher("message_enqueued", ["requestId": requestID, "task_id": taskID,
                            "runId": enqueued.runId, "sessionId": enqueued.sessionId,
                            "textLen": request.message.count, "turn": runTurn ? "started" : "suppressed"])
                        if enqueuedMode, latch.claim() { response(200, ["status": "ok", "ack": "enqueued",
                            "requestId": requestID, "task_id": taskID, "sessionId": enqueued.sessionId,
                            "turn": runTurn ? "started" : "suppressed"]) }
                        if !runTurn {
                            return AgentContactOutcome(state: .completed, parts: [],
                                toolResult: .object(["status": .string("ok"), "ack": .string("enqueued"), "turn": .string("suppressed")]))
                        }
                        prepared = prepared.consuming(enqueued)
                        ingress.session = enqueued.sessionId
                        ingress.run = enqueued.runId
                        let admitted = try await TurnAdmission.admittedRun(turn: ingress, arrival: prepared.arrival(.saved),
                            dataRoot: dataRoot) { turn in
                            let response = try await prepared.chat(on: client, holding: turn, progress: self.chatNoticeSink(requestID: requestID,
                                sessionID: session, runID: requestID))
                            return (response, turn)
                        }
                        let execution: (ChatResponse, Turn)
                        switch admitted {
                        case .ran(let ran): execution = ran
                        case .steered(let steered):
                            return Self.steeredOutcome(steered)
                        }
                        let reply = execution.0
                        produced = reply
                        let result = try await self.settleMessageReply(turn: execution.1, reply, request: request, principal: principal,
                            owner: owner, claudeReplyID: claudeReplyID, replyText: rawText,
                            requestID: requestID, started: started, sessionID: session, enqueued: enqueuedMode)
                        return Self.bridgeOutcome(reply, taskID: taskID, result: result)
                    } catch {
                        if let produced {
                            let detail = "The turn ended with this reply, but its delivery was not recorded: " + error.localizedDescription
                            nativeLog("Bridge task %@: %@", taskID, detail)
                            return Self.bridgeOutcome(produced, taskID: taskID,
                                result: ["status": produced.terminalState?.rawValue ?? "incomplete", "detail": detail])
                        }
                        throw error
                    }
                }
                let task: AgentContactTask
                if accepted.state.terminal { task = accepted }
                else { task = try await tasks.settledBridge(accepted.id, owner: principal.id) }
                self.eventPublisher("message_settled", ["requestId": requestID, "task_id": task.id,
                    "sessionId": session, "state": task.state.rawValue])
                guard latch.claim() else { return }
                if !task.state.terminal {
                    var waiting: [String: Any] = ["requestId": requestID, "sessionId": session, "task_id": task.id,
                        "status": "pending", "original_status": task.state.rawValue, "execution_terminal": false,
                        "execution_result_class": "unknown"]
                    waiting["detail"] = task.detail
                    response(200, waiting)
                    return
                }
                var result = task.toolResult?.foundationObject as? [String: Any]
                    ?? AgentContactRoutes.contactReply(task, requestID: requestID, sessionID: session, offset: 0, maxChars: 8000, door: door)
                result["requestId"] = requestID; result["sessionId"] = session; result["task_id"] = task.id
                result["reply"] = task.state == .completed && !task.steered ? task.text : nil
                result["runId"] = task.canonicalRunID ?? NSNull()
                result["execution_terminal"] = task.state.terminal
                result["execution_result_class"] = task.state == .completed ? "succeeded"
                    : task.state == .failed ? "failed" : task.state.terminal ? "cancelled" : "unknown"
                result["status"] = task.state == .completed ? "completed" : task.state.rawValue
                if task.steered {
                    result["status"] = "steered"
                    result["read_with"] = task.answeringRead(door: door)?.call
                }
                if let detail = task.detail, task.steered || task.state == .failed { result["detail"] = detail }
                if let recovery = task.replyRecovery {
                    result["retrieval_result_class"] = "failed"
                    result["detail"] = [task.detail, recovery.detail].compactMap { $0 }.joined(separator: "\n")
                }
                response(task.state == .failed ? 409 : 200, result)
            } catch {
                self.eventPublisher("message_failed", ["requestId": requestID, "task_id": taskID,
                    "sessionId": session, "detail": error.localizedDescription])
                guard latch.claim() else { return }
                response(409, ["status": "unavailable", "requestId": requestID, "task_id": taskID,
                    "sessionId": session, "detail": error.localizedDescription + ". Inspect this task before resending."])
            }
        }
    }

    static func steeredOutcome(_ steered: TurnAdmission.Steered) -> AgentContactOutcome {
        let request = steered.requestID.map { " Its answer is the reply to request \($0)." } ?? ""
        return AgentContactOutcome(state: .completed, parts: [], detail: "Read by the agent's turn in progress." + request,
            toolResult: .object(["status": .string("steered"), "turnId": .string(steered.turnID), "runId": .string(steered.runID),
                "requestId": steered.requestID.map(JSONValue.string) ?? .null, "context": steered.context.map(JSONValue.string) ?? .null]))
    }

    static func bridgeOutcome(_ response: ChatResponse, taskID: String,
                                      result: [String: Any]) -> AgentContactOutcome {
        let (state, detail) = AgentContactTaskState.settled(response)
        let answer = ChatResponse.answerOnly(response.output, workingCommentaryCharacters: response.workingCommentaryCharacters)
        let said: [AgentContactPart] = answer.isEmpty ? [] : [.text(answer)]
        let commentary = response.output.prefix(max(0, response.workingCommentaryCharacters ?? 0))
        let (parts, failures) = AgentContactPart.carrying(said, response.attachments ?? [], after: commentary, taskID: taskID, here: true)
        let recovery = failures.isEmpty ? nil : AgentContactReplyRecovery(source: DataRootPaths.transcriptSource(response.sessionId ?? ""),
            detail: failures.joined(separator: "; ") + ". Repair the produced files and read this task again; do not repeat the turn.")
        var metadata = result
        for key in ["reply", "runId", "sessionId", "execution_result_class", "execution_terminal"] { metadata.removeValue(forKey: key) }
        return AgentContactOutcome(state: state, parts: parts, detail: detail,
            replyRecovery: recovery, toolResult: JSONValue(fromFoundation: metadata))
    }


    static let scriptSenders: Set<String> = ["install_app.sh"]

    static func withImageSkipNote(_ text: String, _ skips: [String]) -> String {
        guard !skips.isEmpty else { return text }
        let noun = skips.count == 1 ? "image" : "images"
        return text + "\n\n[\(skips.count) \(noun) not attached: " + skips.joined(separator: "; ")
            + ". The sender can resend the file\(skips.count == 1 ? "" : "s").]"
    }

    static func prepareBridgeImages(_ paths: [String]) -> (attachments: [MultimodalAttachment], skips: [String]) {
        let mimes = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp", "gif": "image/gif"]
        var out: [MultimodalAttachment] = []
        var skips: [String] = []
        let limit = 8 * 1024 * 1024
        func read(_ url: URL) -> (Data?, String?) {
            let fd = unsafe Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return (nil, errno == ENOENT ? "not found" : "could not be opened") }
            defer { Darwin.close(fd) }
            var info = stat()
            guard unsafe fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else { return (nil, "not a readable regular file") }
            guard info.st_size <= limit else { return (nil, "over 8 MB") }
            var data = Data(), chunk = [UInt8](repeating: 0, count: 65_536)
            while true {
                guard !Task.isCancelled else { return (nil, "attachment read cancelled") }
                let count = unsafe Darwin.read(fd, &chunk, min(chunk.count, limit - data.count + 1))
                if count < 0, errno == EINTR { continue }
                guard count >= 0 else { return (nil, "could not be read") }
                if count == 0 { break }
                guard count <= limit - data.count else { return (nil, "over 8 MB") }
                data.append(contentsOf: chunk.prefix(count))
            }
            return data.isEmpty ? (nil, "empty file (still being written?)") : (data, nil)
        }
        for (index, raw) in paths.enumerated() {
            let url = URL(fileURLWithPath: raw.trimmingCharacters(in: .whitespacesAndNewlines))
            let name = url.lastPathComponent
            if index >= 4 { skips.append("\(name): past the four-image limit"); continue }
            guard let mime = mimes[url.pathExtension.lowercased()] else { skips.append("\(name): not an image type the bridge takes"); continue }
            let result = read(url)
            guard let data = result.0 else { skips.append("\(name): \(result.1 ?? "could not be read")"); continue }
            out.append(MultimodalAttachment(
                type: "image", base64: data.base64EncodedString(), mime: mime,
                name: url.lastPathComponent, byteSize: data.count, path: url.path
            ))
        }
        return (out, skips)
    }

    static func bridgeAttachmentPayload(
        _ attachments: [MultimodalAttachment]?
    ) -> [[String: Any]] {
        (attachments ?? []).map { attachment in
            [
                "id": attachment.id,
                "type": attachment.type,
                "mime": attachment.mime,
                "name": attachment.name ?? NSNull(),
                "byteSize": attachment.byteSize,
                "path": attachment.path ?? NSNull(),
            ]
        }
    }

    static func validClaudeReplyID(_ messageID: String, owner: String, dataRoot root: URL) throws -> String? {
        let identity = try AgentContactIdentity(dataRoot: root)
        let records = try AgentConversationStore(dataRoot: root).records()
        guard !messageID.isEmpty, messageID.utf8.count <= 128,
              records.contains(where: { identity.canonical($0.agent) == owner && $0.readInput?["message_id"] == .string(messageID) }) else { return nil }
        return messageID
    }

    static func claudeReplyID(_ json: [String: Any], owner: String, dataRoot: URL) throws -> String? {
        guard let named = (json["reply_to"] ?? json["in_reply_to"]) as? String, !named.isEmpty else { return nil }
        return try validClaudeReplyID(named, owner: owner, dataRoot: dataRoot)
    }

    static func recordClaudeReply(to messageID: String, answerID: String, text: String, sessionId: String?, owner: String,
                                   principal: AgentBridgePrincipal, request: TurnRequest, dataRoot: URL) throws {
        let steeredBy: [String] = if case .some(.some(let origin)) = request.origin { origin.peerSources ?? [] } else { [] }
        _ = try AgentConversationStore(dataRoot: dataRoot)
            .settleReply(agent: owner, messageID: messageID, answerID: answerID, text: text, landedIn: sessionId,
                         from: principal.peerID.map { "peer:" + $0 } ?? "another agent", steeredBy: steeredBy, attribution: request.attribution)
    }

    static func settleContactReply(turn: Turn, _ response: ChatResponse, request: TurnRequest,
        principal: AgentBridgePrincipal, owner: String, replyID: String?, answerID: String, replyText: String,
        session: String?, client: TurnRunner,
        sender: any AgentBridgeCompletionSending) async throws {
        guard let replyID else { return }
        try recordClaudeReply(to: replyID, answerID: answerID, text: replyText, sessionId: session,
            owner: owner, principal: principal, request: request, dataRoot: turn.dataRoot)
        try await answerAskingChat(turn: turn, replyTo: replyID, response: response, turnSession: session,
            owner: owner, client: client, sender: sender)
    }

    private static func answerAskingChat(turn: Turn, replyTo messageID: String, response: ChatResponse,
        turnSession: String?, owner: String, client: TurnRunner,
        sender: any AgentBridgeCompletionSending) async throws {
        let dataRoot = turn.dataRoot
        let identity = try AgentContactIdentity(dataRoot: dataRoot)
        let threadOwner = owner.hasPrefix("peer:") ? String(owner.dropFirst(5)) : owner
        let answer = ChatResponse.answerOnly(response.output, workingCommentaryCharacters: response.workingCommentaryCharacters)
        guard response.terminalState == .completed, let turnSession, turnSession == ContactThread.session(owner: threadOwner),
              !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !(response.attachments ?? []).isEmpty,
              let row = try AgentConversationStore(dataRoot: dataRoot).records().first(where: {
                  identity.canonical($0.agent) == owner && $0.readInput?["message_id"] == .string(messageID)
              }), row.scopeSessionID != turnSession else { return }
        let deliveryId = owner + "-reply:" + messageID
        let route = AgentBridgeCompletionRoute(asking: row, turnSessionId: turnSession)
        let digest = SHA256Hex.of(utf8: answer)
        let lifecycle = ReplyCompletionLedger.claudeReplies(dataRoot: dataRoot)
        guard try await lifecycle.claim(deliveryId: deliveryId, requestDigest: digest, sessionId: turnSession,
                                         responseRunId: response.runId, route: route) == .start else { return }
        guard let release = lifecycle.carry(deliveryId) else { throw ReplyCompletionLedger.LifecycleError.requestConflict }
        defer { release() }
        try await lifecycle.cacheResponse(response, deliveryId: deliveryId, requestDigest: digest)
        let delivery = await AgentBridgeCompletionRouter.deliverAnswer(turn: turn, deliveryId: deliveryId, requestDigest: digest,
            text: answer, attachments: response.attachments ?? [],
            route: route, client: client,
            sender: sender, lifecycle: lifecycle, notifyRequestedResult: false)
        if delivery.status != "completed" {
            throw AgentContactFailure(code: -32603, message: "Answer to \(messageID) is \(delivery.status): \(delivery.reason ?? "delivery not confirmed")")
        }
    }

    func chatNoticeSink(
        requestID: String,
        sessionID: String?,
        runID: String? = nil
    ) -> TurnEventSink {
        { [weak self] event in
            guard case .notice(let kind, let text) = event else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            self?.eventPublisher("message_notice", [
                "requestId": requestID,
                "sessionId": sessionID ?? NSNull(),
                "runId": runID ?? NSNull(),
                "noticeKind": String(NativeAgentSecretRedactor.redactText(kind).prefix(80)),
                "text": String(NativeAgentSecretRedactor.redactText(trimmed).prefix(1_000)),
            ])
        }
    }

}
