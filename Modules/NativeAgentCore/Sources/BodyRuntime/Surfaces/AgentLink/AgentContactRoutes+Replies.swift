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
                          waitSeconds: Int = 0, door: String = "/agent/reply", held: AgentContactHeldResponse,
                          principal: AgentBridgePrincipal, tasks: AgentContactTasks) async
        -> (receipt: [String: Any], task: AgentContactTask?) {
        let taskID = Self.taskID(requestID: requestID, sessionID: sessionID, principal: principal, rawContext: door == "agent_reply")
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
            taskID: taskID, offset: offset, maxChars: maxChars, door: door, held: held,
            principal: principal, tasks: tasks)
    }

    static func taskID(requestID: String, sessionID: String, principal: AgentBridgePrincipal, rawContext: Bool = false) -> String {
        let prefix = AgentBridgePrincipal.genericAgentSessionPrefix(owner: principal.id)
        let context = !rawContext && sessionID.hasPrefix(prefix) ? String(sessionID.dropFirst(prefix.count)) : sessionID
        return "na3.\(context).\(requestID)"
    }

    static func retainedReply(requestID: String, sessionID: String, taskID: String,
                              offset: Int, maxChars: Int, door: String, held: AgentContactHeldResponse, principal: AgentBridgePrincipal,
                              tasks: AgentContactTasks) async -> (receipt: [String: Any], task: AgentContactTask?) {
        do {
            let task = try await tasks.get(taskID, owner: principal.id)
            return (contactReply(task, requestID: requestID, sessionID: sessionID, offset: offset, maxChars: maxChars, door: door, held: held), task)
        } catch let failure as AgentContactFailure where failure.isMissing {
            return (["request_id": requestID, "session_id": sessionID, "status": "not_found", "original_outcome": "unknown",
                "evidence": "no_retained_receipt", "retrieval_result_class": "failed",
                "coverage": ["complete": true, "scope": "retained_reply_receipts"],
                "detail": "This contact has no retained reply under these ids. A missing receipt does not prove failure or authorize replay."], nil)
        } catch {
            let detail = error.localizedDescription
            return (["status": "unavailable", "retrieval_result_class": "failed", "evidence": "canonical_task_unreadable",
                "detail": "Retained task or conversation could not be read: \(detail). Preserve the saved evidence; do not resend automatically."], nil)
        }
    }

    struct ReplyTransmission: Sendable {
        let prose: String?
        let files: Bool
        let artifact: ContactReplyReads.Artifact?

        init?(_ receipt: [String: Any]) {
            prose = receipt["reply"] as? String
            files = (receipt["attachments"] as? [[String: Any]])?.isEmpty == false
                || (receipt["delegated_completions"] as? [[String: Any]])?.isEmpty == false
            if let digest = receipt["artifact_id"] as? String, BridgeCore.validMCPArtifact(digest),
               let size = receipt["byte_size"] as? Int, let start = receipt["offset"] as? Int, let end = receipt["next_offset"] as? Int,
               start >= 0, start < end, end <= size, (receipt["base64"] as? String)?.isEmpty == false,
               let fields = receipt["contains"] as? [String] {
                artifact = .init(digest: digest, size: size, bytes: start..<end, prose: fields.contains("reply"))
            } else { artifact = nil }
            guard prose?.isEmpty == false || files || artifact != nil else { return nil }
        }

        func record(_ task: AgentContactTask, tasks: AgentContactTasks, wasTerminal: Bool = true) {
            tasks.recordReplyFetch(task, prose: prose, files: wasTerminal && files, artifact: wasTerminal ? artifact : nil)
        }
    }

    static func fetched(_ receipt: [String: Any], task: AgentContactTask?,
                                tasks: AgentContactTasks) -> (@Sendable () -> Void)? {
        guard let task else { return nil }
        if let transmission = ReplyTransmission(receipt) { return { transmission.record(task, tasks: tasks) } }
        if receipt["reply_artifact"] != nil || receipt["status"] as? String == "steered" {
            return { AgentContactHeldResponse.received(task, dataRoot: tasks.dataRoot) }
        }
        return nil
    }

    static func writeWaitedReply(conn: NWConnection, ack: [String: String], held: AgentContactHeldResponse?, taskID: String, requestID: String,
                                         sessionID: String, owner: String, tasks: AgentContactTasks,
                                         wait: (seconds: Int, progressToken: NativeAgentMCPWire.ID?),
                                         project: NativeAgentMCPWire.MessageProjection) async {
        let read = AgentReplyRead(door: "agent_reply", session: sessionID, request: requestID)
        var carriedHeld = false
        defer {
            if !carriedHeld { read.left(taskID, held: held) }
            conn.cancel()
            held?.settle(carriedHeld)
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
            return
        }
        var retrievalFailure: String?
        do {
            let events = try await tasks.subscribe(taskID, owner: owner)
            await untilSettled(seconds: wait.seconds) {
                var step = 0
                for await event in events {
                    let task: AgentContactTask
                    switch event {
                    case .status(let current, let final):
                        if final { return }
                        task = current
                    case .snapshot(let current): task = current
                    case .artifact: continue
                    }
                    guard let token else { continue }
                    guard !task.state.terminal else { return }
                    let message = read.pending(held: false, detail: task.detail)
                    step += 1
                    let progress: Data
                    do { progress = try frame(NativeAgentMCPWire.progress(token, step: step, message: message)) }
                    catch { nativeLog("Contact progress could not be encoded: %@", error.localizedDescription); conn.cancel(); return }
                    guard await send(progress) else { return }
                }
            }
        } catch { retrievalFailure = "The retained task could not be watched: " + error.localizedDescription }
        var receipt: [String: Any] = ack
        var fetchedTask: AgentContactTask?
        if retrievalFailure == nil {
            do {
                let task = try await tasks.get(taskID, owner: owner)
                receipt.merge(contactReply(task, requestID: requestID, sessionID: sessionID, offset: 0, maxChars: 8000,
                    door: "agent_reply", held: held)) { _, result in result }
                fetchedTask = task
            } catch { retrievalFailure = "The retained task could not be read: " + error.localizedDescription }
        }
        if let retrievalFailure {
            receipt["status"] = "unavailable"
            receipt["retrieval_result_class"] = "failed"
            receipt["detail"] = retrievalFailure + ". The message remains accepted; repair task observation and do not resend it."
        }
        let response = project(200, receipt, held?.mcp ?? ([], 0))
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
            return
        }
        let sent = await send(data)
        if sent, let fields = NativeAgentMCPWire.replyFields(response) { fetched(fields, task: fetchedTask, tasks: tasks)?() }
        carriedHeld = sent && response["error"] == nil
    }

    private static func untilSettled(seconds: Int, _ watch: @escaping @Sendable () async -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await watch() }
            group.addTask { try? await Task.sleep(for: .seconds(seconds)) }
            await group.next()
            group.cancelAll()
        }
    }

    static func contactReply(_ task: AgentContactTask, requestID: String, sessionID: String,
                             offset: Int, maxChars: Int, door: String, held: AgentContactHeldResponse? = nil) -> [String: Any] {
        let expired = task.hasExpiredReplyPayload
        guard (0...1_048_576).contains(offset), (1...16000).contains(maxChars) else {
            return ["status": "invalid_request", "retrieval_result_class": "failed"]
        }
        var receipt: [String: Any] = ["status": expired ? "expired" : task.state.terminal ? "ok" : "pending",
            "retrieval_result_class": expired || task.replyRecovery != nil ? "failed" : task.state.terminal ? "succeeded" : "unknown",
            "execution_result_class": task.executionResultClass.rawValue,
            "execution_terminal": task.state.terminal && task.retainedToolExecution != .unknown,
            "original_status": task.state.rawValue, "request_id": requestID, "session_id": sessionID,
            "run_id": task.canonicalRunID ?? ""]
        if let detail = task.detail { receipt["detail"] = detail }
        if !task.state.terminal {
            return AgentReplyRead(door: door, session: sessionID, request: requestID).waiting(receipt, taskID: task.id, held: held)
        }
        if task.steered {
            receipt["status"] = "steered"
            receipt["read_with"] = task.answeringRead(door: door)?.call
        }
        if expired {
            receipt["reply_payload_expired"] = true
            if task.delegatedCompletions?.isEmpty != false { return receipt }
        } else if !task.steered && (task.state == .completed || task.toolExecutionResultClass != nil) {
            receipt["reply"] = task.text
            receipt["offset"] = 0
            receipt["next_offset"] = task.text.count
            receipt["has_more"] = false
        }
        if let recovery = task.replyRecovery {
            receipt["reply_recovery"] = ["source": recovery.source, "detail": recovery.detail]
            receipt["detail"] = [task.detail, recovery.detail].compactMap { $0 }.joined(separator: "\n")
        }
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
