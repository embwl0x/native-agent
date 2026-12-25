import Foundation
import Network
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentContactRoutes+MCP.swift` | Authenticated MCP transport and retained contact message responses; a session that calls is told to where the agents' sessions stand. |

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
        let session = principal.peerID.map { peer in caller?.conversation(peer: peer) ?? AgentConversationStore.heldThread(peerID: peer) } ?? ""
        func heldResponse(_ door: String) -> AgentContactHeldResponse? {
            do {
                return try AgentContactHeldResponse(principal: principal, dataRoot: dataRoot, via: door, conversation: session)
            } catch {
                BridgeCore.writeJSON(conn, status: 503, obj: AgentContactHeldResponse.failure(error, dataRoot: dataRoot))
                return nil
            }
        }
        let action = NativeAgentMCPWire.parse(body, defaultSession: session)
        if let peer = principal.peerID, let caller {
            let client: String? = if case .opened(let name, _) = action { name } else { nil }
            Task { await Presences.at(dataRoot).arrived(peer: peer, caller: caller, client: client) }
        }
        switch action {
        case .message(let message, let replayBody, let callerName, let reportedThread, let wait, let project):
            guard let held = heldResponse("agent_message") else { return }
            let mcpWait = (seconds: wait.seconds,
                           progressToken: headers["x-nativeagent-relay-sse"] == "1" ? wait.progressToken : nil)
            handleContactMessage(conn: conn, json: message, tasks: self.tasks(),
                peer: peerTurnContext(principal: principal, protocolName: "mcp", requestBody: replayBody), held: held,
                mcp: (callerName.map { (session, $0) }, caller == nil ? nil : reportedThread, mcpWait, project))
        case .relay(let address, let request, let text, let project):
            guard let held = heldResponse("agent_message") else { return }
            Task {
                let problem: String?
                do {
                    try await AgentJobs.receiveRelay(address, request: request, text: text, peer: principal.peerID, caller: caller, root: dataRoot)
                    problem = nil
                } catch { problem = "Relay reply not recorded. Check the address and session." }
                let response = project(problem, held.mcp)
                let carriedHeld = response["error"] == nil
                BridgeCore.writeJSON(conn, status: 200, obj: response, onSent: { held.settle(carriedHeld) }, onFailed: { held.settle(false) })
            }
        case .reply(let request, let session, let offset, let waitSeconds, let artifactID, let project):
            guard let held = heldResponse("agent_reply") else { return }
            Task {
                let tasks = self.tasks()
                let reply = await peerReplyReceipt(requestID: request, sessionID: session,
                    offset: artifactID == nil ? offset : 0, waitSeconds: waitSeconds, principal: principal, tasks: tasks)
                let response = project(reply.receipt, held.mcp)
                let fetched = NativeAgentMCPWire.replyFields(response).flatMap { Self.fetched($0, task: reply.task, tasks: tasks) }
                let carriedHeld = response["error"] == nil
                BridgeCore.writeJSON(conn, status: 200, obj: response, onSent: { fetched?(); held.settle(carriedHeld) },
                                     onFailed: { held.settle(false) })
            }
        case .table(let arguments, let project):
            guard let held = heldResponse("agent_desk") else { return }
            Task {
                let read = await Self.tableRead(arguments, principal: principal, dataRoot: dataRoot)
                let response = project(read.fields, read.failed, held.mcp)
                let carriedHeld = response["error"] == nil
                BridgeCore.writeJSON(conn, status: 200, obj: response, onSent: { held.settle(carriedHeld) }, onFailed: { held.settle(false) })
            }
        case .opened(_, let response):
            BridgeCore.writeJSON(conn, status: 200, obj: response)
        case .immediate(let status, let response):
            BridgeCore.writeJSON(conn, status: status, obj: response)
        case .acceptedNotification:
            conn.send(content: Data("HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
                      completion: .contentProcessed { _ in conn.cancel() })
        }
    }
}
