import Foundation
import Network
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentContactRoutes+MCP.swift` | Authenticated MCP transport and retained contact message responses. |

extension AgentContactRoutes {
    public static func mcpTransportRejection(headers: [String: String], port: UInt16) -> Int? {
        if let origin = headers["origin"], origin != "http://127.0.0.1:\(port)" { return 403 }
        if let version = headers["mcp-protocol-version"], !NativeAgentMCPWire.versions.contains(version) { return 400 }
        let accept = Set((headers["accept"] ?? "").lowercased().split(separator: ",").compactMap {
            $0.split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces)
        })
        guard accept.contains("application/json"), accept.contains("text/event-stream") else { return 406 }
        guard headers["content-type"]?.lowercased().split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespaces) == "application/json" else { return 415 }
        return nil
    }

    func routeMCP(conn: NWConnection, method: String, headers: [String: String], body: Data,
                          principal: AgentBridgePrincipal, dataRoot: URL) {
        if let origin = headers["origin"], origin != "http://127.0.0.1:\(port())" {
            BridgeCore.writeJSON(conn, status: 403, obj: ["error": "unsupported_mcp_origin"])
            return
        }
        guard method == "POST" else {
            BridgeCore.writeJSON(conn, status: 405, obj: ["error": "method_not_allowed"])
            return
        }
        if let rejection = Self.mcpTransportRejection(headers: headers, port: port()) {
            BridgeCore.writeJSON(conn, status: rejection, obj: ["error": "unsupported_mcp_transport_headers"])
            return
        }
        let caller: ContactCaller?
        do { caller = try headers[ContactCaller.header].map(ContactCaller.init(header:)) }
        catch {
            BridgeCore.writeJSON(conn, status: 400, obj: ["error": "invalid_caller_header", "detail": error.localizedDescription])
            return
        }
        // Settle drained pull-host messages only after their response is written; failed responses leave them held.
        let conversations = AgentConversationStore(dataRoot: dataRoot)
        let request = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let tool = request?["method"] as? String == "tools/call" ? (request?["params"] as? [String: Any])?["name"] as? String : nil
        let session = principal.peerID.map { peer in caller?.conversation(peer: peer) ?? AgentConversationStore.heldThread(peerID: peer) } ?? ""
        var refusal: String?
        if tool == "agent_message",
           let name = (((request?["params"] as? [String: Any])?["arguments"] as? [String: Any])?["as"]).flatMap(NativeAgentMCPWire.callerName) {
            do {
                guard let peer = principal.peerID, let contact = try AgentPeerStore(dataRoot: dataRoot).list().first(where: { $0.id == peer }) else {
                    throw AgentConversationStore.Failure(message: "Only a saved contact can take a name; nothing was named.")
                }
                try conversations.take(name, conversation: session, contact: contact)
            } catch { refusal = NativeAgentSecretRedactor.redactText(error.localizedDescription) }
        }
        func wire(_ item: AgentConversationStore.Held) -> [String: String] {
            var message = ["at": NativeTimestampFormat.plainZulu(item.at), "text": item.text, "conversation_id": item.conversation ?? session,
                "conversation_name": item.name]
            message["reply_to"] = item.replyTo
            return message
        }
        let held: AgentConversationStore.HeldDrain
        do {
            if let tool, let peer = principal.peerID {
                held = try conversations.drainHeld(peer: peer, conversation: session, name: principal.displayName ?? principal.id, via: tool) {
                    NativeAgentMCPWire.heldFits($0.map(wire))
                }
            } else { held = .nothing }
        } catch {
            BridgeCore.writeJSON(conn, status: 503, obj: ["error": "held_message_drain_failed",
                "source": conversations.fileURL.path,
                "detail": NativeAgentSecretRedactor.redactText(error.localizedDescription)])
            return
        }
        let taken = held.taken
        let settle = held.settle
        switch NativeAgentMCPWire.parse(request, byteCount: body.count, defaultSession: session,
                                        held: (taken.map(wire), held.remaining), refusal: refusal) {
        case .message(let message, let replayBody, let wait, let project):
            // SSE requires the relay's explicit read capability.
            let mcpWait = (seconds: wait.seconds,
                           progressToken: headers["x-nativeagent-relay-sse"] == "1" ? wait.progressToken : nil)
            handleContactMessage(conn: conn, json: message, tasks: self.tasks(),
                          peer: peerTurnContext(principal: principal, protocolName: "mcp",
                                                // Digest the message, not its JSON-RPC envelope, because retries may change envelope IDs.
                                                requestBody: replayBody),
                          responseProjection: project, mcpWait: mcpWait, settle: settle)
        case .reply(let request, let session, let offset, let waitSeconds, let artifactID, let project):
            Task {
                let tasks = self.tasks()
                let reply = await peerReplyReceipt(requestID: request, sessionID: session,
                    offset: artifactID == nil ? offset : 0, waitSeconds: waitSeconds, principal: principal, tasks: tasks)
                let response = project(reply.receipt)
                let fetched = NativeAgentMCPWire.replyFields(response).flatMap { Self.fetched($0, task: reply.task, tasks: tasks) }
                let carriedHeld = response["error"] == nil
                BridgeCore.writeJSON(conn, status: 200, obj: response, onSent: { fetched?(); settle(carriedHeld) },
                                     onFailed: { settle(false) })
            }
        case .table(let arguments, let project):
            Task {
                let read = await Self.tableRead(arguments, principal: principal, dataRoot: dataRoot)
                let response = project(read.fields, read.failed)
                let carriedHeld = response["error"] == nil
                BridgeCore.writeJSON(conn, status: 200, obj: response, onSent: { settle(carriedHeld) }, onFailed: { settle(false) })
            }
        case .immediate(let status, let response):
            settle(false)
            BridgeCore.writeJSON(conn, status: status, obj: response)
        case .acceptedNotification:
            settle(false)
            conn.send(content: Data("HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
                      completion: .contentProcessed { _ in conn.cancel() })
        }
    }
}
