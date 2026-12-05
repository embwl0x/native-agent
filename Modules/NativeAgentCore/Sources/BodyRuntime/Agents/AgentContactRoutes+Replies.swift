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
// Blueprint: | `AgentContactRoutes+Replies.swift` | Retained reply projection, HTTP and SSE delivery and exact reply-fetch accounting. |

extension AgentContactRoutes {
    func peerReplyReceipt(requestID: String, sessionID: String, offset: Int = 0, maxChars: Int = 8000,
                                  waitSeconds: Int = 0, principal: AgentBridgePrincipal, tasks: AgentContactTasks) async -> (receipt: [String: Any],
                                      task: AgentContactTask?) {
        // Protocol context locates the task; the contact’s canonical session owns its turn.
        let taskID = Self.taskID(requestID: requestID, sessionID: sessionID, principal: principal)
        if waitSeconds > 0 {
            do {
                let events = try await tasks.subscribe(taskID, owner: principal.id)
                await Self.untilSettled(seconds: waitSeconds) {
                    for await event in events { if case .status(_, final: true) = event { return } }
                }
            } catch {
                return (["status": "unavailable", "retrieval_result_class": "failed", "evidence": "canonical_task_wait_unavailable",
                    "request_id": requestID, "session_id": sessionID,
                    "detail": """
                        The retained task could not be watched: \(error.localizedDescription). Repair task observation; do not repeat the message.
                        """], nil)
            }
        }
        return await Self.retainedReply(requestID: requestID, sessionID: sessionID,
            taskID: taskID, offset: offset, maxChars: maxChars,
            principal: principal, tasks: tasks)
    }

    static func taskID(requestID: String, sessionID: String, principal: AgentBridgePrincipal) -> String {
        let protocolSession = NativeAgentMCPWire.validSession(sessionID) || NativeAgentA2AWire.validContext(sessionID)
        let prefix = AgentBridgePrincipal.genericAgentSessionPrefix(owner: principal.id)
        let context = !protocolSession && sessionID.hasPrefix(prefix) ? String(sessionID.dropFirst(prefix.count)) : sessionID
        return "na3.\(context).\(requestID)"
    }

    static func retainedReply(requestID: String, sessionID: String, taskID: String,
                              offset: Int, maxChars: Int, principal: AgentBridgePrincipal,
                                      tasks: AgentContactTasks) async -> (receipt: [String: Any], task: AgentContactTask?) {
        do {
            let task = try await tasks.get(taskID, owner: principal.id)
            return (contactReply(task, requestID: requestID, sessionID: sessionID, offset: offset, maxChars: maxChars), task)
        } catch let failure as AgentContactFailure where failure.isMissing {
            return (["request_id": requestID, "session_id": sessionID, "status": "not_found", "original_outcome": "unknown",
                "evidence": "no_retained_receipt", "retrieval_result_class": "failed",
                "coverage": ["complete": true, "scope": "retained_reply_receipts"],
                "detail": "This contact has no retained reply under these ids. A missing receipt does not prove failure or authorize replay."], nil)
        } catch {
            let detail = (error as? AgentContactFailure)?.message ?? error.localizedDescription
            return (["status": "unavailable", "retrieval_result_class": "failed", "evidence": "canonical_task_unreadable",
                "detail": "Retained task or conversation could not be read: \(detail). Preserve the saved evidence; do not resend automatically."], nil)
        }
    }

    struct ReplyTransmission: Sendable {
        let prose: String?
        let offset: Int
        let files: Bool

        init?(_ receipt: [String: Any]) {
            prose = receipt["reply"] as? String
            offset = receipt["offset"] as? Int ?? 0
            // Oversized attachments count when their last artifact chunk has been transmitted.
            files = (receipt["attachments"] as? [[String: Any]])?.isEmpty == false
                || (receipt["delegated_completions"] as? [[String: Any]])?.isEmpty == false
                || (receipt["artifact_id"] != nil && receipt["has_more"] as? Bool == false
                    && (receipt["base64"] as? String)?.isEmpty == false)
            guard prose?.isEmpty == false || files else { return nil }
        }

        func record(_ task: AgentContactTask, tasks: AgentContactTasks, wasTerminal: Bool = true) async {
            await tasks.recordReplyFetch(task, prose: prose, offset: offset, files: wasTerminal && files)
        }
    }

    static func fetched(_ receipt: [String: Any], task: AgentContactTask?,
                                tasks: AgentContactTasks) -> (@Sendable () -> Void)? {
        guard let task, let transmission = ReplyTransmission(receipt) else { return nil }
        return { Task { await transmission.record(task, tasks: tasks) } }
    }

    /// Hold the HTTP response until settlement or the caller’s bound to avoid polling. Progress tokens select SSE; ending either wait leaves the retained
    /// task, receipt and replay claim untouched.
    static func writeWaitedReply(conn: NWConnection, ack: [String: Any], taskID: String, requestID: String,
                                         sessionID: String, owner: String, tasks: AgentContactTasks,
                                         wait: (seconds: Int, progressToken: NativeAgentMCPWire.ID?),
                                         project: @escaping @Sendable (Int, [String: Any]) -> [String: Any],
                                         settle: (@Sendable (Bool) -> Void)?) async {
        // Whatever ended the wait, held messages it carried that were not written stay held.
        var carriedHeld = false
        defer { settle?(carriedHeld) }
        let ackData: Data
        do { ackData = try JSONSerialization.data(withJSONObject: ack) }
        catch {
            BridgeCore.writeJSON(conn, status: 500, obj: ["error": "acknowledgment_encoding_failed", "detail": error.localizedDescription])
            return
        }
        carriedHeld = await writeWaitedReplyBody(conn: conn, ackData: ackData, taskID: taskID, requestID: requestID,
            sessionID: sessionID, owner: owner, tasks: tasks, wait: wait, project: project)
        conn.cancel()
    }

    private static func writeWaitedReplyBody(conn: NWConnection, ackData: Data, taskID: String, requestID: String,
                                             sessionID: String, owner: String, tasks: AgentContactTasks,
                                             wait: (seconds: Int, progressToken: NativeAgentMCPWire.ID?),
                                             project: @escaping @Sendable (Int, [String: Any]) -> [String: Any]) async -> Bool {
        let ack: [String: Any]
        do {
            guard let object = try JSONSerialization.jsonObject(with: ackData) as? [String: Any] else {
                throw AgentContactFailure(code: -32603, message: "The retained acknowledgment is not an object")
            }
            ack = object
        } catch {
            BridgeCore.writeJSON(conn, status: 500, obj: ["error": "acknowledgment_decoding_failed", "detail": error.localizedDescription])
            return false
        }
        @Sendable func send(_ data: Data) async -> Bool {
            do { try await AgentContactSSE.send(data, on: conn); return true }
            catch { return false }
        }
        @Sendable func frame(_ object: [String: Any]) throws -> Data {
            var data = Data("event: message\ndata: ".utf8)
            data.append(try JSONSerialization.data(withJSONObject: object))
            data.append(Data("\n\n".utf8))
            return data
        }
        let token = wait.progressToken
        if token != nil, await !send(Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n".utf8)) {
            return false
        }
        var retrievalFailure: String?
        do {
            let events = try await tasks.subscribe(taskID, owner: owner)
            let agent = PeerFacingIdentity.agentName
            await untilSettled(seconds: wait.seconds) {
                var step = 0, last = Date.distantPast
                for await event in events {
                    let task: AgentContactTask
                    switch event {
                    case .status(let current, let final):
                        if final { return }
                        task = current
                    case .snapshot(let current), .artifact(let current, _, _, _, _): task = current
                    }
                    guard let token, Date().timeIntervalSince(last) >= 0.5 else { continue }
                    let message = task.state == .inputRequired ? (task.detail ?? "Waiting for the user")
                        : task.text.isEmpty ? "\(agent) is working" : String(task.text.suffix(2000))
                    last = Date(); step += 1
                    let progress: Data
                    do { progress = try frame(NativeAgentMCPWire.progress(token, step: step, message: message)) }
                    catch { nativeLog("Contact progress could not be encoded: %@", error.localizedDescription); conn.cancel(); return }
                    guard await send(progress) else { return }
                }
            }
        } catch { retrievalFailure = "The retained task could not be watched: " + error.localizedDescription }
        var receipt = ack
        var fetchedTask: AgentContactTask?
        if retrievalFailure == nil {
            do {
                let task = try await tasks.get(taskID, owner: owner)
                receipt.merge(contactReply(task, requestID: requestID, sessionID: sessionID, offset: 0, maxChars: 8000)) { ack, _ in ack }
                fetchedTask = task
            } catch { retrievalFailure = "The retained task could not be read: " + error.localizedDescription }
        }
        if let retrievalFailure {
            receipt["status"] = "unavailable"
            receipt["retrieval_result_class"] = "failed"
            receipt["detail"] = retrievalFailure + ". The message remains accepted; repair task observation and do not resend it."
        }
        let response = project(200, receipt)
        let data: Data
        do {
            if token != nil {
                data = try frame(response)
            } else {
                let body = try JSONSerialization.data(withJSONObject: response)
                var packet = Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
                packet.append(body)
                data = packet
            }
        } catch {
            nativeLog("Contact result could not be encoded: %@", error.localizedDescription)
            return false
        }
        let sent = await send(data)
        if sent, let fields = NativeAgentMCPWire.replyFields(response) { fetched(fields, task: fetchedTask, tasks: tasks)?() }
        return sent && response["error"] == nil
    }

    private static func untilSettled(seconds: Int, _ watch: @escaping @Sendable () async -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await watch() }
            group.addTask { try? await Task.sleep(for: .seconds(seconds)) }
            await group.next()
            group.cancelAll()
        }
    }

    public static func contactReply(_ task: AgentContactTask, requestID: String, sessionID: String,
                             offset: Int, maxChars: Int) -> [String: Any] {
        let expired = task.hasExpiredReplyPayload
        let reply = expired ? "" : task.state == .failed && task.toolExecutionResultClass == nil
            ? [task.text, task.detail ?? "The reply could not be completed. Work: outcome unknown."].filter { !$0.isEmpty }.joined(separator: "\n\n")
            : task.text
        guard offset >= 0, (expired || offset <= reply.count), (1...16000).contains(maxChars) else { return ["status": "invalid_request",
            "retrieval_result_class": "failed"] }
        var receipt: [String: Any] = ["status": expired ? "expired" : task.state.terminal ? "ok" : "pending",
            "retrieval_result_class": expired || task.replyRecovery != nil ? "failed" : task.state.terminal ? "succeeded" : "unknown",
            "execution_result_class": task.executionResultClass.rawValue,
            "execution_terminal": task.state.terminal,
            "original_status": task.state.rawValue, "request_id": requestID, "session_id": sessionID,
            "run_id": task.canonicalRunID ?? ""]
        if let detail = task.detail { receipt["detail"] = detail }
        if expired {
            receipt["reply_payload_expired"] = true
            if task.delegatedCompletions?.isEmpty != false { return receipt }
        } else {
            let slice = String(reply.dropFirst(offset).prefix(maxChars))
            receipt["reply"] = slice
            receipt["offset"] = offset
            receipt["next_offset"] = offset + slice.count
            receipt["has_more"] = offset + slice.count < reply.count
        }
        if let recovery = task.replyRecovery {
            receipt["reply_recovery"] = ["source": recovery.source, "detail": recovery.detail]
            receipt["detail"] = [task.detail, recovery.detail].compactMap { $0 }.joined(separator: "\n")
        }
        // Canonical file parts carry their bytes. Builder results additionally retain their door's attachment descriptors (including saved paths); return that
        // live payload at the same top-level keys its readers use.
        receipt["attachments"] = task.parts.enumerated().compactMap { index, part -> [String: Any]? in
            guard case .file(let name, let mediaType, let bytes, _) = part else { return nil }
            return ["id": "\(task.id):\(index)", "type": mediaType.hasPrefix("image/") ? "image" : "file",
                "mime": mediaType, "name": name, "byteSize": bytes.count,
                "base64": bytes.base64EncodedString(), "path": NSNull()]
        }
        if let result = task.toolResult {
            receipt["result"] = result.foundationObject
            if case .object(let fields) = result {
                for key in ["attachments", "completionDelivery", "deliveryId"] {
                    if let value = fields[key] { receipt[key] = value.foundationObject }
                }
            }
        }
        if let completions = task.delegatedCompletions {
            receipt["delegated_completions"] = completions.sorted { $0.key < $1.key }.map {
                var completion: [String: Any] = ["artifact_id": $0.key, "parts": [$0.value.wire03]]
                if case .text = $0.value {
                    completion["read_with"] = ["tool": "agent_reply", "arguments": ["session_id": sessionID, "request_id": $0.key]]
                }
                return completion
            }
        }
        if let failure = task.failure, let data = try? JSONEncoder().encode(failure),
           let object = try? JSONSerialization.jsonObject(with: data) {
            receipt["provider_failure"] = object
            receipt["work"] = failure.work.rawValue
        }
        return receipt
    }

    static func peerInteger(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, number.doubleValue == Double(number.intValue) else { return nil }
        return number.intValue
    }
}
