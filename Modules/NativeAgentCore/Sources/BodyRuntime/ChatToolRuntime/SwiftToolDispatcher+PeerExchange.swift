import MacNerves
import SenseCore
import Foundation
import NativeAgentShared
import DeskCore
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import UniformTypeIdentifiers
// Blueprint: | `SwiftToolDispatcher+PeerExchange.swift` | A2A and NativeAgent exchange, delivery evidence and settlement |

extension SwiftToolDispatcher {
    private struct PeerExchange {
        let invocation: ChatToolInvocation
        let args: PeerConversationArgs
        let peer: AgentPeerContact
        let agent: String
        let sending: Bool
        let token: String?
        let text: String?
        let fileParts: [JSONValue]
        let outgoingFiles: [JSONValue]
        let conversation: String?
        let message: String?
        let task: String?
        let localRequestID: String
    }
    private enum PeerRequest {
        case finished(JSONValue)
        case ready(AgentA2AWire.Request, a2aInterface: AgentA2AWire.Interface?, a2aRecipe: AgentRecipeStore.Recipe?)
    }
    func peerExchange(turn: Turn, invocation: ChatToolInvocation, args: PeerConversationArgs, peer: AgentPeerContact, agent: String,
                              sending: Bool, store: AgentPeerStore) async throws -> JSONValue {
        let text = try Self.peerString(args.message?.text, "text", max: 64000, required: sending)
        // All files must be admitted before any network operation. Retain only these checked bytes across card discovery and request construction.
        var fileParts: [JSONValue] = []
        var outgoingFiles: [JSONValue] = []
        var attachmentBytes = 0
        if sending {
            for file in args.message?.files ?? [] {
                let path = file.path
                let attachment = try await SwiftNativeSecurityCenter.outgoingAttachment(path, dataRoot: dataRoot,
                    maximumBytes: 8 * 1024 * 1024 - attachmentBytes, turn: turn)
                attachmentBytes += attachment.bytes.count
                outgoingFiles.append(.object(["name": .string(attachment.file.lastPathComponent),
                    "byteSize": .int(Int64(attachment.bytes.count)),
                    "sha256": .string(SHA256Hex.of(attachment.bytes))]))
                fileParts.append(.object(["raw": .string(attachment.bytes.base64EncodedString()),
                    "filename": .string(attachment.file.lastPathComponent),
                    // The receiver checks the same resolver (NativeAgentA2AWire+Parts); one map, both sides.
                    "mediaType": .string(ChatAttachmentTypeResolver.typeAndMime(forExtension: attachment.file.pathExtension.lowercased())?.mime
                        ?? UTType(filenameExtension: attachment.file.pathExtension)?.preferredMIMEType ?? "application/octet-stream")]))
            }
        }
        let requestedConversation = try Self.peerString(args.conversationID, "conversation_id", max: 512, required: false)
        // The receiving app owns the contact's session namespace. On first send, let it select the conversation and retain its returned ID.
        let conversation = requestedConversation
        let message = try Self.peerString(args.messageID, "message_id", max: 512, required: false)
        let task = try Self.peerString(args.taskID, "task_id", max: 512, required: false)
        if peer.transport == .nativeAgent {
            guard task == nil, sending || (message != nil && conversation != nil),
                  !sending || message == nil || UUID(uuidString: message!) != nil else {
                throw AgentCommunicationError.invalid("""
                    NativeAgent uses conversation_id and receipt message_id; send message_id must be a UUID; task_id is unsupported
                    """)
            }
            guard (conversation?.utf8.count ?? 0) <= 128, (message?.utf8.count ?? 0) <= 128 else {
                throw AgentCommunicationError.invalid("NativeAgent identity exceeds 128 bytes")
            }
            _ = try Self.peerPage(args.reading?.offset, "offset", default: 0, range: 0...1_048_576)
            _ = try Self.peerPage(args.reading?.maxChars, "max_chars", default: 8000, range: 1...16000)
        } else {
            guard args.reading?.offset == nil, args.reading?.maxChars == nil, sending || (message == nil && conversation == nil) else {
                throw AgentCommunicationError.invalid("""
                    A2A read takes task_id or listing filters; offset, max_chars, message_id and conversation_id are unsupported for read
                    """)
            }
        }
        guard peer.credentialKey == nil || usesCanonicalBody else {
            throw AgentCommunicationError.invalid("peer credentials are unavailable outside the canonical app")
        }
        let token = peer.credentialKey == nil ? nil : try AgentPeerCredentials.read(peerID: peer.id)
        if peer.credentialKey != nil && token == nil { throw AgentCommunicationError.invalid("configured peer credential is unavailable") }
        var available = false
        defer { if !available { store.recordUnavailable(peerID: peer.id) } }
        let localRequestID = UUID().uuidString.lowercased()
        // The attested door id rides beside the display name: the taint latch keys trust by it.
        var envelope: [String: JSONValue] = ["agent": .string(agent), "agent_id": .string("peer:" + peer.id),
            "transport": .string(peer.transport.rawValue),
            "local_request_id": .string(localRequestID), "automatic_polling": .bool(false)]
        let exchange = PeerExchange(invocation: invocation, args: args, peer: peer, agent: agent, sending: sending, token: token, text: text,
            fileParts: fileParts, outgoingFiles: outgoingFiles, conversation: conversation, message: message, task: task,
            localRequestID: localRequestID)
        let request: AgentA2AWire.Request, a2aInterface: AgentA2AWire.Interface?, a2aRecipe: AgentRecipeStore.Recipe?
        switch try await peerRequest(exchange, envelope: &envelope, available: &available) {
        case .finished(let result): return result
        case .ready(let ready, let interface, let recipe):
            request = ready
            a2aInterface = interface
            a2aRecipe = recipe
        }
        return try await sendPeerRequest(exchange, request: request, a2aInterface: a2aInterface, a2aRecipe: a2aRecipe, store: store,
                                         envelope: &envelope, available: &available)
    }
    private func bindPeerHandle(_ exchange: PeerExchange, message: String?, conversation: String?, task: String? = nil) throws {
        let sending = exchange.sending, invocation = exchange.invocation, peer = exchange.peer, agent = exchange.agent
        guard sending, let target = invocation.liveTarget else { return }
        var read: [String: JSONValue] = [:]
        if peer.transport == .nativeAgent || task != nil,
           case .object(let action)? = AgentConversationRouting.readLocator(agent: agent,
               message: message.map(JSONValue.string), conversation: conversation.map(JSONValue.string), task: task.map(JSONValue.string)),
           case .object(let input)? = action["input"] {
            read = input; read["details"] = .bool(true)
        }
        try AgentConversationStore(dataRoot: target.dataRoot).handle(target, conversationID: conversation, messageID: message, readInput: read)
    }
    private func peerFinished(_ exchange: PeerExchange, _ fields: [String: JSONValue]) -> JSONValue {
        let peer = exchange.peer, agent = exchange.agent, token = exchange.token, sending = exchange.sending, args = exchange.args
        var result = fields
        // A2A direct messages have no GetMessage endpoint. Only a task can provide an A2A recovery route; NativeAgent uses its receipt.
        if peer.transport == .nativeAgent || fields["task_id"] != nil,
           let locator = AgentConversationRouting.readLocator(agent: agent,
                message: fields["message_id"], conversation: fields["conversation_id"], task: fields["task_id"]) {
            result["read_with"] = locator
        }
        let redacted = Self.peerRedact(.object(result), token: token)
        return sending ? redacted : AgentConversationView.read(redacted, agent: agent, input: args.wire)
    }
    private func peerRequest(_ exchange: PeerExchange, envelope: inout [String: JSONValue], available: inout Bool) async throws -> PeerRequest {
        let invocation = exchange.invocation, args = exchange.args, peer = exchange.peer, sending = exchange.sending, token = exchange.token,
            text = exchange.text, fileParts = exchange.fileParts, outgoingFiles = exchange.outgoingFiles, conversation = exchange.conversation,
            message = exchange.message, task = exchange.task, localRequestID = exchange.localRequestID
        let request: AgentA2AWire.Request
        if !outgoingFiles.isEmpty { envelope["outgoing_files"] = .array(outgoingFiles) }
        var a2aInterface: AgentA2AWire.Interface?
        var a2aRecipe: AgentRecipeStore.Recipe?
        if peer.transport == .a2a {
            // Dry runs check the declared peer card without sending.
            let checked = await AgentPeerDiscovery.a2aCheck(conversation: invocation.conversation, peer, bearerToken: token, sending: sending)
            let reply = ToolResult(.object(checked.receipt))
            guard let selected = checked.interface else {
                available = reply.status == checked.receipt["status"]?.stringValue
                    && (reply.said("passed") || reply.said("repaired"))
                return .finished(peerFinished(exchange, envelope.merging(checked.receipt) { $1 }))
            }
            a2aInterface = selected
            a2aRecipe = checked.recipe
            if sending {
                let outgoingID = message ?? UUID().uuidString.lowercased()
                try bindPeerHandle(exchange, message: outgoingID, conversation: conversation, task: task)
                envelope["outgoing_message_id"] = .string(outgoingID)
                let push: JSONValue?
                if selected.version == "1.0", selected.pushNotifications, AgentA2AWire.isLoopback(selected.endpoint), usesCanonicalBody {
                    guard let a2aPushConfiguration else {
                        throw ToolFailureError("The local A2A callback configuration owner is not mounted. No message was sent.", effects: .none,
                            owner: "NativeAgent engine ports", tap: "Open the installed NativeAgent app",
                            code: "agent_callback_owner_unavailable", instruction: "Repair the installed app's callback owner before sending.")
                    }
                    push = try await a2aPushConfiguration(peer)
                } else { push = nil }
                envelope["push_notifications"] = .string(push == nil
                    ? "Unavailable: this app receives webhooks only on loopback. Using streaming or task reads."
                    : "A running loopback webhook is offered to this local peer; task reads remain available.")
                request = try AgentA2AWire.messageRequest(text: text!, messageID: outgoingID, contextID: conversation,
                    taskID: task, interface: selected, requestID: localRequestID, streaming: selected.streaming, pushConfiguration: push, fileParts: fileParts)
            } else if task == nil {
                var filters: [String: JSONValue] = [:]
                let supplied = args.wire
                for (input, wire) in ["page_size": "pageSize", "page_token": "pageToken", "status": "status", "context_id": "contextId",
                    "history_length": "historyLength", "include_artifacts": "includeArtifacts", "status_timestamp_after": "statusTimestampAfter"] {
                    filters[wire] = supplied[input]
                }
                let result = try await AgentPeerDiscovery.listTasks(conversation: invocation.conversation, filters, interface: selected, bearerToken: token,
                    requestID: localRequestID)
                available = true
                envelope["status"] = .string("ok")
                if case .object(let fields) = result {
                    envelope["tasks"] = fields["tasks"] ?? .array([])
                    envelope["next_page_token"] = fields["nextPageToken"] ?? .string("")
                    envelope["page_size"] = fields["pageSize"] ?? .int(0)
                    envelope["total_size"] = fields["totalSize"] ?? .int(0)
                }
                envelope["completed"] = .bool(false)
                envelope["untrusted_remote_data"] = .bool(PeerDataTaintDispatcher.containsPeerText(envelope["tasks"] ?? .null))
                return .finished(Self.peerRedact(.object(envelope), token: token))
            } else {
                if await AgentA2APushReceiver.shared.consume(peerID: peer.id, taskID: task!) {
                    envelope["push_update_received"] = .bool(true)
                }
                request = try AgentA2AWire.taskRequest(taskID: task!, interface: selected, requestID: localRequestID)
            }
        } else {
            let cardURL = peer.endpoint.appendingPathComponent("agent/card")
            let response = try await AgentPeerHTTP.get(cardURL, bearerToken: token)
            if !(200..<300).contains(response.statusCode) {
                Self.peerFailure(.init(cause: .http(status: response.statusCode,
                    detail: (try? response.json?.serialize(pretty: false)) ?? ""), work: .nothingRan), into: &envelope)
                return .finished(peerFinished(exchange, envelope))
            }
            guard (200..<300).contains(response.statusCode), case .object(let card)? = response.json,
                  card["protocol"] == .string("nativeagent-bridge"), card["version"] == .string("1.0") else {
                throw AgentCommunicationError.invalid("unsupported or unavailable NativeAgent card; no message sent")
            }
            var body: [String: JSONValue] = [:]
            if sending {
                body["text"] = .string(text!)
                let remoteRequestID = message ?? localRequestID
                try bindPeerHandle(exchange, message: remoteRequestID, conversation: conversation)
                body["request_id"] = .string(remoteRequestID)
                envelope["message_id"] = .string(remoteRequestID)
                if let conversation { body["sessionId"] = .string(conversation) }
            } else {
                body = ["request_id": .string(message!), "session_id": .string(conversation!),
                    "offset": .int(Int64(try Self.peerPage(args.reading?.offset, "offset", default: 0, range: 0...1_048_576))),
                    "max_chars": .int(Int64(try Self.peerPage(args.reading?.maxChars, "max_chars", default: 8000, range: 1...16000)))]
            }
            request = AgentA2AWire.Request(url: peer.endpoint.appendingPathComponent(sending ? "agent/message" : "agent/reply"),
                httpMethod: "POST", headers: ["Content-Type": "application/json"], body: .object(body), requestID: nil)
        }
        return .ready(request, a2aInterface: a2aInterface, a2aRecipe: a2aRecipe)
    }
    /// Sends the request and reads what came back; a transport or validation failure is an unknown outcome, never a resend.
    private func sendPeerRequest(_ exchange: PeerExchange, request: AgentA2AWire.Request, a2aInterface: AgentA2AWire.Interface?,
                                 a2aRecipe: AgentRecipeStore.Recipe?, store: AgentPeerStore, envelope: inout [String: JSONValue],
                                 available: inout Bool) async throws -> JSONValue {
        let invocation = exchange.invocation, peer = exchange.peer, sending = exchange.sending, token = exchange.token,
            conversation = exchange.conversation, message = exchange.message, task = exchange.task
        if let conversation { envelope["conversation_id"] = .string(conversation) }
        if let task { envelope["task_id"] = .string(task) }
        if !sending, let message { envelope["message_id"] = .string(message) }
        do {
            let response = try await AgentPeerHTTP.send(conversation: invocation.conversation, request, bearerToken: token)
            envelope["http_status"] = .int(Int64(response.statusCode))
            if response.interrupted { envelope["interrupted"] = .bool(true) }
            guard (200..<300).contains(response.statusCode) else {
                let detail = (try? response.json?.serialize(pretty: false)) ?? ""
                let cause = ProviderFailure.http(status: response.statusCode, detail: detail)
                Self.peerFailure(ProviderFailure.Report(cause: cause, work: .outcomeUnknown), into: &envelope)
                return peerFinished(exchange, envelope)
            }
            if let interface = a2aInterface {
                let result: AgentA2AWire.Result
                if request.isStreaming {
                    let receipt = response.receipt
                    envelope["interrupted"] = .bool(response.interrupted || receipt?.interrupted != false)
                    guard let receipt,
                        let value = receipt.result else { throw AgentCommunicationError.invalid(
                        "No answer arrived. The work may still be running; do not resend automatically.") }
                    result = value
                    if receipt.interrupted { envelope["detail"] = .string("""
                        The connection ended before an outcome arrived. Read this task again; do not resend the message.
                        """) }
                    else if response.interrupted { envelope["detail"] = .string("""
                        The connection was interrupted after the reported outcome arrived. Do not resend the message.
                        """) }
                } else {
                    guard let payload = response.json else { throw AgentCommunicationError.invalid("No answer arrived. Do not resend automatically.") }
                    result = try AgentA2AWire.normalizeResponse(payload, interface: interface,
                        expectedRequestID: request.requestID, expectedTaskID: sending ? nil : task)
                }
                if let conversation, let returned = result.contextID, conversation != returned {
                    throw AgentCommunicationError.invalid("conversation identity mismatch")
                }
                envelope["status"] = .string(result.state)
                envelope["reply"] = .string(result.text)
                envelope["completed"] = .bool(result.completed)
                envelope["terminal"] = .bool(result.terminal)
                envelope["needs_input"] = .bool(result.needsInput)
                envelope["needs_authentication"] = .bool(result.needsAuthentication)
                if result.needsInput { envelope["detail"] = .string("The other agent needs an answer before continuing.") }
                if result.needsAuthentication { envelope["detail"] = .string("The other agent needs access before continuing.") }
                if let value = result.taskID { envelope["task_id"] = .string(value) }
                if sending, let id = result.taskID, ["submitted", "working", "input-required", "completed", "failed", "canceled"].contains(result.state) {
                    envelope["recipient_evidence"] = MessageFacts.evidence("a2a_recipient_task", id)
                }
                if let value = result.contextID { envelope["conversation_id"] = .string(value) }
                if let value = result.messageID { envelope["message_id"] = .string(value) }
                if result.failure == nil, result.kind == "message" || result.completed {
                    if result.parts.contains(where: { $0.objectValue?["text"]?.nonblankString != nil }) {
                        envelope["reply_evidence_id"] = result.messageID.map(JSONValue.string)
                    } else if let artifact = result.artifacts.first(where: { artifact in
                        guard case .array(let parts)? = artifact.objectValue?["parts"] else { return false }
                        return parts.contains { $0.objectValue?["text"]?.nonblankString != nil }
                    }) {
                        envelope["reply_evidence_id"] = artifact.objectValue?["artifactId"]
                    }
                }
                envelope["parts"] = .array(result.parts)
                envelope["artifacts"] = .array(result.artifacts)
                if let failure = result.failure { Self.peerFailure(failure, into: &envelope) }
                envelope["untrusted_remote_data"] = .bool(PeerDataTaintDispatcher.containsPeerText(.object([
                    "reply": .string(result.text), "parts": .array(result.parts),
                    "artifacts": .array(result.artifacts)
                ])))
            } else {
                guard let payload = response.json, case .object(let row) = payload, case .string(let status)? = row["status"] else {
                    throw AgentCommunicationError.invalid("peer reply shape")
                }
                if !sending {
                    guard row["request_id"] == .string(message!), row["session_id"] == .string(conversation!) else {
                        throw AgentCommunicationError.invalid("receipt identity mismatch")
                    }
                } else {
                    guard row["requestId"] == envelope["message_id"] else {
                        throw AgentCommunicationError.invalid("message identity mismatch")
                    }
                    if let conversation, row["sessionId"] != .string(conversation) {
                        throw AgentCommunicationError.invalid("conversation identity mismatch")
                    }
                }
                envelope["status"] = row["ack"] == .string("enqueued") ? .string("enqueued") : .string(status)
                if sending, row["ack"] == .string("enqueued"), row["sessionId"]?.nonblankString != nil,
                   let task = row["task_id"]?.nonblankString {
                    envelope["recipient_evidence"] = MessageFacts.evidence("native_recipient_transcript", task)
                }
                if let value = row["requestId"] { envelope["message_id"] = value }
                if let value = row["sessionId"] { envelope["conversation_id"] = value }
                if let value = row["runId"] ?? row["run_id"] { envelope["run_id"] = value }
                envelope["remote_evidence"] = payload
                for key in ["reply", "detail", "work", "provider_failure"] {
                    if let value = row[key] { envelope[key] = value }
                }
                // Peer-supplied error details remain peer text even when projected into the local failure envelope.
                let gaveDetail = if case .string(let given)? = row["detail"] {
                    !given.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } else { false }
                let failed = ChatToolOutcome.ExactResultClass(rawValue: row["execution_result_class"]?.stringValue ?? "")?.isFailure == true
                if row["execution_result_class"] == .string("succeeded"), row["execution_terminal"] == .bool(true),
                   row["retrieval_result_class"] != .string("failed"), row["reply"]?.nonblankString != nil,
                   let id = envelope["run_id"]?.nonblankString {
                    envelope["reply_evidence_id"] = .string(id)
                }
                var promoted = false
                if !gaveDetail, failed,
                   case .object(let failure) = ChatToolOutcome.normalizedFailure(.object(["status": .string("failed"), "result": payload])),
                   case .string(let why)? = failure["message"] {
                    envelope["detail"] = .string(why)
                    promoted = true
                }
                for key in ["retrieval_result_class", "execution_result_class"] { envelope[key] = row[key] }
                if !sending { envelope["terminal"] = row["execution_terminal"] }
                envelope["untrusted_remote_data"] = .bool(promoted || PeerDataTaintDispatcher.containsPeerText(payload))
            }
            // Acceptance is not a reply; promote answered state only when peer-authored content actually arrived.
            if sending {
                if a2aInterface != nil { envelope["sent"] = .bool(true) }
                if case .string(let reply)? = envelope["reply"], !reply.isEmpty {
                    store.recordProof(peerID: peer.id, inbound: true, outbound: true)
                    if envelope["needs_authentication"] != .bool(true),
                       envelope["needs_input"] != .bool(true),
                       envelope["terminal"] != .bool(true) || envelope["completed"] == .bool(true) {
                        store.recordRoundTrip(peerID: peer.id, workspace: "Remote workspace (not reported)", recipe: a2aRecipe)
                    }
                } else {
                    store.recordProof(peerID: peer.id, outbound: true)
                }
            }
            available = envelope["needs_authentication"] != .bool(true)
                && envelope["status"] != .string("failed")
            return peerFinished(exchange, envelope)
        } catch {
            envelope["status"] = .string(sending ? "outcome_unknown" : "unavailable")
            envelope["detail"] = .string("""
                Transport or response validation did not establish an outcome. IDs are correlation, not proof of acceptance or deduplication. \
                NativeAgent recovery requires both message_id and a known conversation_id. Do not resend automatically.
                """)
            if let wire = error as? AgentA2AWire.WireError, case .invalid = wire {
                envelope["reason"] = .string("malformed_remote_evidence")
                envelope["detail"] = .string(wire.localizedDescription + ". Completion is unconfirmed; do not resend automatically.")
                envelope["response_failure"] = ChatToolOutcome.failure(error: wire)
            } else if let failure = ProviderFailure.report(error, work: .outcomeUnknown) {
                Self.peerFailure(failure, into: &envelope)
            } else if case .remote(_, let message) = error as? AgentA2AWire.WireError {
                let cause = ProviderFailure.wire(message)
                Self.peerFailure(.init(cause: cause, work: .outcomeUnknown), into: &envelope)
            }
            return peerFinished(exchange, envelope)
        }
    }

    static func peerRedact(_ value: JSONValue, token: String?) -> JSONValue {
        guard let token, !token.isEmpty else { return value }
        switch value {
        case .string(let text): return .string(text.replacingOccurrences(of: token, with: "[redacted]"))
        case .array(let values): return .array(values.map { peerRedact($0, token: token) })
        case .object(let values):
            var cleaned: [String: JSONValue] = [:]
            for (key, value) in values { cleaned[key.replacingOccurrences(of: token, with: "[redacted]")] = peerRedact(value, token: token) }
            return .object(cleaned)
        default: return value
        }
    }

    private static func peerPage(_ number: DoorNumberLiteral?, _ key: String, default fallback: Int, range: ClosedRange<Int>) throws -> Int {
        guard let number else { return fallback }
        guard let integer = number.wire.exactIntegerValue, range.contains(integer) else {
            throw AgentCommunicationError.invalid("invalid \(key)")
        }
        return integer
    }
}
