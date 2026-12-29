import Foundation
import MacNerves
import CoreFoundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `NativeAgentMCPWire.swift` | MCP negotiation, parsing, caller-supplied request identity and reply projection |

enum NativeAgentMCPWire {
    typealias MessageProjection = @Sendable (Int, [String: Any], Held) -> [String: Any]

    enum Action {
        case message(body: [String: Any], replayBody: Data, callerName: String?, reportedThread: UUID?,
                     wait: (seconds: Int, progressToken: ID?),
                     project: MessageProjection)
        case relay(address: String, request: String, text: String, project: @Sendable (String?, Held) -> [String: Any])
        case reply(requestID: String, sessionID: String, offset: Int, waitSeconds: Int, artifactID: String?,
                   project: @Sendable ([String: Any], Held) -> [String: Any])
        case table(arguments: [String: JSONValue], project: @Sendable ([String: Any], Bool, Held) -> [String: Any])
        case opened(client: String?, body: [String: Any])
        case immediate(status: Int, body: [String: Any])
        case acceptedNotification
    }

    static let versions = ["2025-11-25", "2025-06-18", "2025-03-26"]
    static let defaultWaitSeconds = 0
    static let maximumWaitSeconds = 300

    enum ID: Sendable {
        case string(String), number(Int64), null
        var value: Any {
            switch self {
            case .string(let value): return value
            case .number(let value): return value
            case .null: return NSNull()
            }
        }
    }

    typealias Held = (messages: [[String: String]], remaining: Int)

    static func parse(_ body: Data, session: inout String, initialized: String?) -> Action {
        guard body.count <= 100_000, let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return failure(.null, code: -32700, message: "Expected one bounded JSON-RPC request.")
        }
        let id: ID
        if let text = json["id"] as? String, text.utf8.count <= 256 { id = .string(text) }
        else if let number = json["id"] as? NSNumber,
                CFGetTypeID(number) != CFBooleanGetTypeID(),
                number.stringValue == String(number.int64Value) { id = .number(number.int64Value) }
        else if json["id"] == nil { id = .null }
        else { return failure(.null, code: -32600, message: "Invalid request ID.") }
        guard json["jsonrpc"] as? String == "2.0", let method = json["method"] as? String else {
            return failure(id, code: -32600, message: "Expected JSON-RPC 2.0 method.")
        }
        if json["id"] == nil {
            return method.hasPrefix("notifications/") ? .acceptedNotification
                : failure(.null, code: -32600, message: "Requests require an ID.")
        }
        guard json["params"] == nil || json["params"] is [String: Any] else {
            return failure(id, code: -32602, message: "params must be an object.")
        }
        let params = json["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            guard let requested = params["protocolVersion"] as? String,
                  params["capabilities"] is [String: Any], let client = params["clientInfo"] as? [String: Any] else {
                return failure(id, code: -32602, message: "Initialization requires protocolVersion, capabilities and clientInfo.")
            }
            session = ContactCaller.scoped(session, hint: ContactCaller.sessionHint(params), name: nil)
            let name = ["title", "name"].lazy.compactMap { client[$0] as? String }.first { !$0.isEmpty }
            return .opened(client: name, body: ["jsonrpc": "2.0", "id": id.value, "result": [
                "protocolVersion": versions.contains(requested) ? requested : versions[0],
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "NativeAgent", "version": "1.0"],
                "instructions": """
                    Talk with \(PeerFacingIdentity.agentName) via agent_message. If enqueued, keep both IDs for agent_reply. Never resend for a missing reply. \
                    Use a relay's ask reply_to one question at a time and report once. agent_desk reads the shared Desk. \(heldNote)
                    """
            ] as [String: Any]])
        case "ping": return success(id, result: [:])
        case "tools/list":
            guard params["cursor"] == nil else {
                return failure(id, code: -32602, message: "This complete tool list has no cursor.")
            }
            do { return success(id, result: ["tools": try tools()]) }
            catch { return failure(id, code: -32603, message: "The tool list could not be built: \(error.localizedDescription)") }
        case "tools/call":
            let args = params["arguments"] as? [String: Any]
            let name = params["name"] as? String == "agent_message" ? args?["as"].flatMap(callerName) : nil
            let call = ContactCaller.sessionHint(params)
            let hint: String?
            if let call, let initialized, call != initialized { hint = initialized + ":" + call }
            else { hint = call ?? initialized }
            if let supplied = args?["session_id"] as? String, BridgeCore.validMCPSession(supplied),
               supplied.hasPrefix(session + "-") || (name == nil && hint == nil && supplied == session) {
                session = supplied
            } else {
                session = ContactCaller.scoped(session, hint: hint, name: name)
            }
            return callTool(id, params: params, defaultSession: session)
        default: return failure(id, code: -32601, message: "Method not supported.")
        }
    }

    private static func callTool(_ id: ID, params: [String: Any], defaultSession: String?) -> Action {
        guard let name = params["name"] as? String,
              let args = params["arguments"] as? [String: Any] else {
            return failure(id, code: -32602, message: "Tool name and arguments are required.")
        }
        if name == "agent_message" {
            return parseMessage(id, args: args, params: params, defaultSession: defaultSession)
        }
        if name == "agent_reply" {
            return parseReply(id, args: args)
        }
        if name == "agent_desk" {
            return .table(arguments: args.mapValues { JSONValue(fromFoundation: $0) }, project: { fields, failed, held in
                toolResult(id, fields: fields, failed: failed, held: held)
            })
        }
        return failure(id, code: -32602, message: "Unknown tool. Use tools/list.")
    }

    private static func parseMessage(_ id: ID, args: [String: Any], params: [String: Any], defaultSession: String?) -> Action {
        guard Set(args.keys).isSubset(of: ["text", "session_id", "request_id", "wait_seconds", "reply_to", "as"]),
              let text = args["text"] as? String, BridgeCore.validMCPMessage(text) else {
            return failure(id, code: -32602, message: "Provide nonempty text up to \(BridgeCore.mcpMessageByteCap) UTF-8 bytes and optional session/request IDs.")
        }
        let name = args["as"].flatMap(callerName)
        guard args["as"] == nil || name != nil else {
            return failure(id, code: -32602, message: "as is a short name for your own conversation: nonblank, at most 120 characters.")
        }
        let session: String
        if let supplied = args["session_id"] {
            guard let value = supplied as? String, BridgeCore.validMCPSession(value) else {
                return failure(id, code: -32602, message: "Continue only the exact MCP session ID previously returned.")
            }
            session = value
        } else { session = defaultSession ?? "mcp-" + UUID().uuidString.lowercased() }
        guard let supplied = args["request_id"], let request = supplied as? String,
              BridgeCore.exactUUID(request) else {
            return failure(id, code: -32602, message: """
                request_id is required and must be a canonical UUID. It is this message's replay key: retry the same message under the same \
                request_id, and use a new one only for new content.
                """)
        }
        guard let seconds = wholeNumber(args["wait_seconds"] ?? defaultWaitSeconds, in: 0...maximumWaitSeconds) else {
            return failure(id, code: -32602, message: "wait_seconds must be an integer from 0 through \(maximumWaitSeconds).")
        }
        let metadata = params["_meta"] as? [String: Any]
        let rawToken = metadata?["progressToken"]
        let reportedThread = (metadata?["threadId"] as? String).flatMap { value -> UUID? in
            guard session == defaultSession, value.utf8.count == 36, BridgeCore.exactUUID(value) else { return nil }
            return UUID(uuidString: value)
        }
        var token: ID?
        if let text = rawToken as? String, text.utf8.count <= 256 { token = .string(text) }
        else if let number = rawToken as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                number.stringValue == String(number.int64Value) { token = .number(number.int64Value) }
        var message: [String: Any] = ["text": text, "sessionId": session, "request_id": request]
        if let supplied = args["reply_to"] {
            if let address = supplied as? String, address.hasPrefix("q.") || address.hasPrefix("r.") {
                guard BridgeCore.exactUUID(String(address.dropFirst(2))), name == nil else {
                    return failure(id, code: -32602, message: "Use the relay's exact reply_to, without as.")
                }
                return .relay(address: address, request: request, text: text, project: { problem, held in
                    var fields: [String: Any] = ["status": problem == nil ? "completed" : "rejected", "request_id": request,
                        "session_id": session, "reply_to": address]
                    fields["detail"] = problem
                    return toolResult(id, fields: fields, failed: problem != nil, held: held)
                })
            }
            guard let named = supplied as? String, BridgeCore.exactUUID(named) else {
                return failure(id, code: -32602, message: "reply_to is the reply_to of a held message you were given.")
            }
            message["reply_to"] = named
        }
        var sent = message
        let implicitSession = args["session_id"] == nil
        if implicitSession { sent.removeValue(forKey: "sessionId") }
        if let name { sent["as"] = name }
        guard let data = try? JSONSerialization.data(withJSONObject: sent, options: .sortedKeys) else {
            return failure(id, code: -32603, message: "Could not encode message.")
        }
        let agent = PeerFacingIdentity.agentName
        return .message(body: message, replayBody: data, callerName: name, reportedThread: reportedThread,
                        wait: (seconds, token), project: { [requested = session] status, receipt, held in
            let recorded = receipt["sessionId"] as? String
            let matched = status == 200 && receipt["requestId"] as? String == request
                && (recorded == requested || (implicitSession && recorded.map(BridgeCore.validMCPSession) == true))
            let session = matched ? (recorded ?? requested) : requested
            if matched, receipt["ack"] as? String == "completed", let answered = receipt["reply_to"] as? String {
                var fields: [String: Any] = ["status": "completed", "session_id": session, "request_id": request,
                    "reply_to": answered, "detail": receipt["detail"] ?? "The held send was answered.",
                    "execution_terminal": true, "execution_result_class": "succeeded"]
                fields["held_error"] = receipt["held_error"]
                return toolResult(id, fields: fields, failed: false, held: held)
            }
            let accepted = matched && receipt["ack"] as? String == "enqueued"
            var result: [String: Any] = [
                "status": accepted ? "enqueued" : "outcome_unknown",
                "session_id": session, "request_id": request,
                "read_with": ["tool": "agent_reply", "arguments": ["session_id": session, "request_id": request]],
                "detail": accepted ? (receipt["detail"] ?? "Queued.")
                    : "No successful enqueue acknowledgement. Read retained evidence before considering another send."
            ]
            result["held_error"] = receipt["held_error"]
            if status >= 400 && status < 500 { result["status"] = "rejected" }
            if !accepted, let detail = receipt["detail"] { result["detail"] = detail }
            var failed = !accepted
            if accepted, let state = receipt["original_status"] as? String {
                for key in ["reply", "attachments", "completionDelivery", "deliveryId", "offset", "has_more", "next_offset", "original_status", "run_id",
                    "provider_failure", "work", "delegated_completions", "retrieval_result_class", "execution_result_class",
                        "execution_terminal", "reply_recovery", "reply_payload_expired"] {
                    result[key] = receipt[key]
                }
                let execution = ChatToolOutcome.ExactResultClass(rawValue: receipt["execution_result_class"] as? String ?? "")
                if execution == .succeeded, let steered = receipt["result"] as? [String: Any], steered["status"] as? String == "steered" {
                    result["status"] = "steered"
                    result["detail"] = receipt["detail"]
                    result["read_with"] = receipt["read_with"]
                } else if execution == .succeeded {
                    result["status"] = "answered"
                    result["detail"] = "\(agent) answered."
                } else if execution?.isFailure == true {
                    result["status"] = state
                    result["detail"] = receipt["detail"] ?? "The turn did not finish. Do not resend automatically."
                    failed = true
                }
            }
            if let retrieval = receipt["retrieval_result_class"] {
                result["retrieval_result_class"] = retrieval
            }
            if receipt["retrieval_result_class"] as? String == "failed" {
                if receipt["reply_payload_expired"] as? Bool == true {
                    result["status"] = "expired"
                    result["read_with"] = nil
                } else if accepted { result["status"] = "enqueued" }
                result["detail"] = receipt["detail"]
                result["evidence"] = receipt["evidence"]
                failed = true
            }
            return toolResult(id, fields: result, failed: failed, held: held)
        })
    }

    private static func parseReply(_ id: ID, args: [String: Any]) -> Action {
        guard Set(args.keys).isSubset(of: ["session_id", "request_id", "offset", "wait_seconds", "artifact_id"]),
              let session = args["session_id"] as? String, BridgeCore.validReplyContext(session),
              let request = args["request_id"] as? String, BridgeCore.exactUUID(request) else {
            return failure(id, code: -32602, message: "Use the exact returned session and request IDs.")
        }
        let artifactID: String?
        if let raw = args["artifact_id"] {
            guard let value = raw as? String, BridgeCore.validMCPArtifact(value) else {
                return failure(id, code: -32602, message: "artifact_id must be the exact returned reply_artifact id.")
            }
            artifactID = value
        } else { artifactID = nil }
        var offset = 0
        if let raw = args["offset"] {
            guard let value = wholeNumber(raw, in: BridgeCore.mcpOffsets(artifact: artifactID != nil)) else {
                return failure(id, code: -32602, message: "offset must be a nonnegative integer; prose offsets are at most \(BridgeCore.mcpProseOffsetLimit).")
            }
            offset = value
        }
        var waitSeconds = 0
        if let raw = args["wait_seconds"] {
            guard let value = wholeNumber(raw, in: 0...maximumWaitSeconds) else {
                return failure(id, code: -32602, message: "wait_seconds must be an integer from 0 through \(maximumWaitSeconds).")
            }
            waitSeconds = value
        }
        let readOffset = offset
        return .reply(requestID: request, sessionID: session, offset: readOffset, waitSeconds: waitSeconds, artifactID: artifactID,
                      project: { receipt, held in
            if let artifactID, receipt["status"] as? String != "pending" {
                let chunk = artifactChunk(receipt, id: artifactID, offset: readOffset, session: session, request: request)
                return toolResult(id, fields: chunk, failed: chunk["retrieval_result_class"] as? String == "failed", held: held)
            }
            let allowed: Set<String> = ["status", "read_with", "held_error", "reply", "attachments", "completionDelivery", "deliveryId", "request_id", "session_id",
                "run_id", "offset", "next_offset", "has_more", "evidence", "coverage", "original_status", "original_outcome", "detail",
                    "provider_failure", "work", "delegated_completions", "wait_ignored", "retrieval_result_class", "execution_result_class",
                        "execution_terminal", "reply_recovery", "reply_payload_expired"]
            return toolResult(id, fields: receipt.filter { allowed.contains($0.key) },
                              failed: ["retrieval_result_class", "execution_result_class"].contains {
                                  ChatToolOutcome.ExactResultClass(rawValue: receipt[$0] as? String ?? "")?.isFailure == true
                              },
                              held: held)
        })
    }

    static func progress(_ token: ID, step: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "method": "notifications/progress",
         "params": ["progressToken": token.value, "progress": step, "message": message]]
    }

    private static func wholeNumber(_ raw: Any, in range: ClosedRange<Int>) -> Int? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue == Double(value.intValue), range.contains(value.intValue) else { return nil }
        return value.intValue
    }

    private static func callerName(_ raw: Any) -> String? {
        guard let text = raw as? String else { return nil }
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name.count > 120 ? nil : name
    }

    private static func failure(_ id: ID, code: Int, message: String) -> Action {
        .immediate(status: 200, body: ["jsonrpc": "2.0", "id": id.value,
                                      "error": ["code": code, "message": message]])
    }

    private static func success(_ id: ID, result: [String: Any]) -> Action {
        .immediate(status: 200, body: ["jsonrpc": "2.0", "id": id.value, "result": result])
    }

    static let heldBudget = 256 * 1024

    static func heldFits(_ messages: [[String: String]]) -> Bool {
        guard let inner = try? JSONSerialization.data(withJSONObject: messages),
              let outer = try? JSONSerialization.data(withJSONObject: [String(decoding: inner, as: UTF8.self)]) else { return false }
        return inner.count + outer.count <= heldBudget
    }

    private static func artifactPayload(_ fields: [String: Any]) throws -> [String: Any] {
        var payload = fields.filter { ["attachments", "delegated_completions"].contains($0.key) }
        if let reply = fields["reply"] as? String {
            let data = try JSONSerialization.data(withJSONObject: [reply])
            let quoted = try JSONSerialization.data(withJSONObject: [String(decoding: data, as: UTF8.self)])
            if data.count + quoted.count > BridgeCore.mcpResponseByteCap - heldBudget - 16_384 {
                payload["reply"] = reply
            }
        }
        return payload
    }

    private static func artifactChunk(_ receipt: [String: Any], id: String, offset: Int, session: String, request: String) -> [String: Any] {
        do {
            let payload = try artifactPayload(receipt)
            if payload.isEmpty, receipt["retrieval_result_class"] as? String == "failed" { return receipt }
            let bytes = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            guard SHA256Hex.of(bytes) == id else {
                return ["status": "unavailable", "retrieval_result_class": "failed", "detail":
                    "This retained payload no longer matches artifact_id. Read the reply's current evidence; no message was repeated."]
            }
            guard offset <= bytes.count else {
                return ["status": "invalid_request", "retrieval_result_class": "failed", "detail": "Artifact offset exceeds its byte size."]
            }
            let end = offset + min(BridgeCore.mcpArtifactChunkByteCap, bytes.count - offset)
            var chunk: [String: Any] = ["status": "ok", "retrieval_result_class": "succeeded", "session_id": session, "request_id": request,
                "artifact_id": id, "mime": "application/json", "byte_size": bytes.count, "contains": payload.keys.sorted(),
                "offset": offset, "next_offset": end, "has_more": end < bytes.count,
                "base64": bytes.subdata(in: offset..<end).base64EncodedString()]
            chunk["reply_recovery"] = receipt["reply_recovery"]
            return chunk
        } catch {
            return ["status": "unavailable", "retrieval_result_class": "failed",
                "detail": "The retained payload could not be encoded. Repair its projection; do not resend the message."]
        }
    }

    static func replyFields(_ response: [String: Any]) -> [String: Any]? {
        (response["result"] as? [String: Any])?["structuredContent"] as? [String: Any]
    }

    private static func envelope(_ id: ID, fields: [String: Any], failed: Bool, held: Held) throws -> [String: Any] {
        var fields = fields
        if !held.messages.isEmpty || held.remaining > 0 {
            fields["held_messages"] = held.messages
            fields["held_remaining"] = held.remaining
        }
        let data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        return ["jsonrpc": "2.0", "id": id.value, "result": [
            "content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]],
            "structuredContent": fields, "isError": failed
        ]]
    }

    private static func toolResult(_ id: ID, fields: [String: Any], failed: Bool, held: Held = ([], 0)) -> [String: Any] {
        do {
            let full = try envelope(id, fields: fields, failed: failed, held: held)
            if try JSONSerialization.data(withJSONObject: full).count <= BridgeCore.mcpResponseByteCap { return full }
            let payload = try artifactPayload(fields)
            var bounded = fields.filter { payload[$0.key] == nil }
            if !payload.isEmpty {
                guard let session = fields["session_id"] as? String, let request = fields["request_id"] as? String else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let bytes = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
                let digest = SHA256Hex.of(bytes)
                if payload["reply"] != nil {
                    bounded["detail"] = "The whole answer is in reply_artifact. Follow its read_with and join the decoded bytes."
                }
                bounded["reply_artifact"] = ["id": digest, "mime": "application/json", "byte_size": bytes.count,
                    "contains": payload.keys.sorted(),
                    "read_with": ["tool": "agent_reply", "arguments": ["session_id": session, "request_id": request,
                        "artifact_id": digest, "offset": 0]]]
            }
            let reference = try envelope(id, fields: bounded, failed: failed, held: held)
            if try JSONSerialization.data(withJSONObject: reference).count <= BridgeCore.mcpResponseByteCap { return reference }
            bounded = bounded.filter { ["status", "session_id", "request_id", "original_status", "execution_result_class", "execution_terminal",
                "reply_artifact"].contains($0.key) }
            bounded["retrieval_result_class"] = "failed"
            bounded["detail"] = "The retained reply projection exceeds the MCP response bound. Repair its projection; do not resend the message."
            let unavailable = try envelope(id, fields: bounded, failed: true, held: held)
            guard try JSONSerialization.data(withJSONObject: unavailable).count <= BridgeCore.mcpResponseByteCap else {
                throw CocoaError(.fileReadTooLarge)
            }
            return unavailable
        } catch {
            return ["jsonrpc": "2.0", "id": id.value, "error": ["code": -32603,
                "message": "The retained tool result could not be encoded within the MCP response bound. Repair its projection; do not repeat the action."]]
        }
    }

    static var heldNote: String {
        """
            Every agent_message, agent_reply and agent_desk result may also carry held_messages: what \(PeerFacingIdentity.agentName) wrote to \
            you, oldest first, each {at, text, conversation_id, conversation_name, request_id for late answers, reply_to for questions}, \
            with held_remaining saying how many \
            more wait for your next call. Messages in your own conversation come only to you; one from a conversation whose caller has ended \
            comes to whoever calls next, named by its conversation_name, unless its caller named it: then it waits for whichever session holds \
            that name. They are delivered by being returned there and nowhere else, so read them \
            every time; answer one with agent_message, session_id set to its conversation_id and reply_to set to its reply_to. Only a message \
            carrying its reply_to is its answer, and only the first one.
            """
    }

    static func tools() throws -> [[String: Any]] {
        let agent = PeerFacingIdentity.agentName
        guard case .object(var table) = try ToolDispatcher.tableReadParameters(),
              case .object(var properties)? = table["properties"] else { throw ToolFailureError("The table schema is unavailable.", effects: .none) }
        properties["do"] = .object(["type": .string("string"), "enum": .array(["put", "cross", "remove"].map(JSONValue.string)),
            "description": .string("Optional table action, only for a trusted contact at the table; omit to read. All other work goes through agent_message.")])
        for key in ["id", "type", "text", "color", "kind", "size", "from", "to", "fromSide", "toSide", "label", "item"] {
            properties[key] = .object(["type": .string("string")])
        }
        for key in ["x", "y", "w", "h", "width"] { properties[key] = .object(["type": .string("number")]) }
        properties["type"] = .object(["type": .string("string"),
            "enum": .array(["shape", "text", "container", "arrow", "stroke"].map(JSONValue.string))])
        properties["text"] = .object(["type": .string("string"), "maxLength": .int(2_000)])
        properties["points"] = .object(["type": .string("array"), "items": .object(["type": .string("number")])])
        table["properties"] = .object(properties)
        return [
            ["name": "agent_message", "description": """
                Talk with \(agent). Name your session with as. Relay replies reach the job. A held reply_to returns completed. \
                wait_seconds returns answered with the whole reply or enqueued without drafts. Follow read_with or get the answer once \
                in held_messages. \(heldNote)
                """,
             "inputSchema": ["type": "object", "properties": [
                "text": ["type": "string", "maxLength": BridgeCore.mcpMessageByteCap,
                         "description": "Nonblank, at most \(BridgeCore.mcpMessageByteCap) UTF-8 bytes."],
                "session_id": ["type": "string",
                    "description": """
                        Repeat as or use the returned ID. Answer held messages with their conversation_id.
                        """],
                "as": ["type": "string", "maxLength": 120, "description": """
                    Optional. A short name for your own conversation with \(agent), such as your name. Only you name your session, and one \
                    session holds a name at a time: taking it takes it from an earlier session, with the messages still held for that name. \
                    Once the name is taken, what \(agent) sends to it after its session has ended waits for the next session that takes it.
                    """],
                "reply_to": ["type": "string", "description": """
                    Answer a held reply_to once. For a relay use ask for each question and report once at the end.
                    """],
                "request_id": ["type": "string", "description": """
                    Required canonical UUID you generate. It is this message's replay key: a retry of the SAME message must carry the same \
                    request_id, and new content needs a new one. Never resend solely because a reply is missing.
                    """],
                "wait_seconds": ["type": "integer", "minimum": 0, "maximum": maximumWaitSeconds, "default": defaultWaitSeconds,
                                 "description": """
                                     Reply wait in seconds. Zero returns on enqueue or when the held message is answered.
                                     """]
             ], "required": ["text", "request_id"], "additionalProperties": false],
             "annotations": ["readOnlyHint": false, "idempotentHint": false, "openWorldHint": true]],
            ["name": "agent_reply", "description": """
                Read \(agent)'s whole answer from the start. wait_seconds waits for settlement. Pending gives read_with and holds the \
                answer for held_messages. Never resend for missing evidence. For reply_artifact follow read_with, then artifact_id and \
                next_offset until has_more is false. Join decoded base64 chunks as JSON. \(heldNote)
                """,
             "inputSchema": ["type": "object", "properties": [
                "session_id": ["type": "string"], "request_id": ["type": "string"],
                "offset": ["type": "integer", "minimum": 0, "description": "Byte offset with artifact_id. Prose always starts at zero."],
                "artifact_id": ["type": "string", "description": "Optional exact reply_artifact id; reads bounded chunks."],
                "wait_seconds": ["type": "integer", "minimum": 0, "maximum": maximumWaitSeconds, "default": 0,
                                 "description": "How long this call waits for a reply still in progress; back the moment it settles. 0 reads it as it is now."]
             ], "required": ["session_id", "request_id"], "additionalProperties": false],
             "annotations": ["readOnlyHint": true, "idempotentHint": true, "openWorldHint": false]],
            ["name": "agent_desk", "description": """
                piece:"\(BoardDocument.tableRef)" reads \(agent)'s standing table, its marks and live cards: any saved contact may. The rest of \
                \(agent)'s Desk is yours once the user has brought you to the table or trusts you: the same reading \(agent) has of it, \
                with handles. With handle, read one item. on_the_table lists pieces laid on that item while it is open on the board. \
                A make_ref reads that piece's source. next_read and next_archive_read name \(agent)'s own desk_read and desk.read: pass their \
                arguments to agent_desk. It reads when do is omitted. A trusted contact can use do:put|cross|remove with table action fields: add signed marks \
                or readable item/piece cards, edit or remove only its own elements, and cross any element. A put with type and no id mints e plus \
                twelve lowercase hex digits. Crossing an item card marks the card \
                without closing the item. Everything else, including make.add and Desk changes, is \(agent)'s: ask with agent_message. \
                Not at the table, it says how to get there. \(heldNote)
                """,
             "inputSchema": JSONValue.object(table).foundationObject,
             "annotations": ["readOnlyHint": false, "idempotentHint": false, "openWorldHint": false]]
        ]
    }
}
