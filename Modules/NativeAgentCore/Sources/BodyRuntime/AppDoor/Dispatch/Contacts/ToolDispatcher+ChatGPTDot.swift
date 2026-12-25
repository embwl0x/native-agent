import MacNerves
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `ToolDispatcher+ChatGPTDot.swift` | `ToolDispatcher`: `chatGPTDotReadiness`, `chatGPTDotMessage` |

extension ToolDispatcher {
    public func chatGPTDotReadiness() async -> JSONValue {
        dotTransport?.reconnect()
        return dotTransport?.snapshot.readiness ?? ChatGPTDotIPCTransport.snapshot(at: dataRoot).readiness
    }

    func chatGPTDotMessage(turn: Turn, _ args: PeerConversationArgs, peer: AgentPeerContact, sending: Bool) async throws -> JSONValue {
        guard args.taskID == nil, args.messageID == nil else {
            throw AgentCommunicationError.invalid(.oneConversation, "Dot has one conversation; read or send to the contact.")
        }
        guard let dotTransport else {
            return .object(["status": .string("unavailable"), "detail": .string("Dot's conversation is unavailable.")])
        }
        if sending {
            guard let text = args.message?.text,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= 64000 else {
                throw AgentCommunicationError.invalid(.textInvalid, "Dot messages require text of at most 64000 characters.")
            }
            let status = ChatGPTDotIPCTransport.sendStatus
            if status.inboundOnly {
                return .object(["status": .string("unavailable"), "sent": .bool(false), "completed": .bool(false),
                    "reason": .string("inbound_only"), "effects": .string("none"),
                    "detail": .string(status.detail),
                    "remedy": .object(["kind": .string("none"), "next_call": .null,
                        "instruction": .string(
                            "Nothing was sent, and no retry will deliver it. Tell the user; Dot's next message to you arrives on its own.")])])
            }
            var input: [String: JSONValue] = ["action": .string("send")]
            input["conversation_id"] = args.conversationID.map(JSONValue.string)
            input["text"] = .string(text + dotReplyFooter)
            let receipt = await dotHelper(input, peer: peer, life: turn.enclosingCall)
            return await settle { [self] in
                let reply = ToolResult(receipt)
                var result = receipt
                if case .object(let fields) = result,
                   (reply.said("sent") && reply.status == fields["status"]?.stringValue) || fields["sent"] == .bool(true) {
                    AgentPeerStore(dataRoot: dataRoot).recordProof(peerID: peer.id, outbound: true)
                    var sent = fields
                    let retained: Bool
                    do {
                        _ = try await dotTransport.conversation(turn, dataRoot, peer, [result], text, nil)
                        retained = true
                    } catch {
                        retained = false
                        sent["detail"] = .string("ChatGPT accepted the message, but its local transcript could not be saved. Nothing was resent.")
                    }
                    if let id = fields["client_user_message_id"]?.nonblankString {
                        sent["message_facts"] = ChatGPTDotConversation.sendFacts(id: id, agent: "peer:" + peer.id, retained: retained)
                    }
                    result = .object(sent)
                } else if case .object(var fields) = result,
                          !(reply.said("busy") && reply.status == fields["status"]?.stringValue) {
                    if fields["sent"] == .bool(false) {
                        fields["effects"] = .string("none")
                        if reply.remedy == nil {
                            fields["remedy"] = .object(["kind": .string("none"), "next_call": .null,
                                "instruction": .string("Nothing was sent. Do what the detail names, or tell the user why.")])
                        }
                        result = .object(fields)
                    }
                }
                return result
            }
        }
        let conversation = try await dotTransport.conversation(turn, dataRoot, peer, [], nil, args.conversationID)
        guard !dotTransport.snapshot.available, case .object(var fields) = conversation else { return conversation }
        fields["state_detail"] = .string(dotTransport.snapshot.detail)
        fields["can_start_turn"] = .bool(false)
        return .object(fields)
    }

    var dotReplyFooter: String {
        let name = PersonaCompiler.agentDisplayName(dataRoot: dataRoot)
        return """
            \n\n— From \(name) via NativeAgent. Reply right here in this chat; your reply reaches \(name) automatically. To send \(name) something \
            later, start the message with \"Agent,\".
            """
    }

    private func dotHelper(_ input: [String: JSONValue], peer: AgentPeerContact, life: TurnDeadline?) async -> JSONValue {
        let environment = AgentBridgeRuntime.processEnvironment()
        func unavailable(_ reason: String, _ detail: String, remedy: JSONValue) -> JSONValue {
            return .object(["status": .string("unavailable"), "sent": .bool(false), "completed": .bool(false),
                "reason": .string(reason), "effects": .string("none"), "detail": .string(detail), "remedy": remedy])
        }
        guard let helper = AgentBridgeRuntime.helperURL(named: "chatgpt_dot_ipc.js", dataRoot: dataRoot) else {
            return unavailable("dot_helper_missing",
                "Dot's helper is missing at \(AgentBridgeRuntime.expectedHelperPath(named: "chatgpt_dot_ipc.js", dataRoot: dataRoot).path).",
                remedy: Repair.remedy(owner: "Dot helper", nextCall: nil,
                    tap: "Tell the user: this copy of NativeAgent is missing chatgpt_dot_ipc.js.",
                        instruction: "Report the missing Dot helper to the user."))
        }
        guard let node = AgentBridgeRuntime.executableURL(environment: environment) else {
            return unavailable("dot_runtime_missing", "Node.js is missing from the helper's executable search path.",
                remedy: Repair.remedy(owner: "Node.js", nextCall: nil,
                    tap: "Node.js installer → install Node.js", instruction: "Install Node.js on the app's executable search path."))
        }
        let bytes: Data
        do { bytes = try JSONEncoder().encode(JSONValue.object(input)) }
        catch {
            return unavailable("dot_request_encoding_failed", "Dot's request could not be encoded: \(error.localizedDescription)",
                remedy: .object(["kind": .string("inspect"),
                    "instruction": .string("Read Dot's current conversation_id, then send the original message with that string; no helper ran."),
                    "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("agent.read"),
                        "args": .object(["agent": .string("peer:" + peer.id)])])])]))
        }
        func unconfirmed(_ reason: String, status: String, evidence: [String: JSONValue]) -> JSONValue {
            var fields = evidence
            fields.merge(["status": .string(status), "sent": .null, "completed": .null,
                "reason": .string(reason), "effects": .string("unknown"),
                "detail": .string("Dot send acknowledgement is unavailable; delivery and reply are unconfirmed. Nothing was resent."),
                "remedy": Repair.reconcile(instruction: "Read the retained Dot conversation and inspect the original send in ChatGPT before another send.",
                    nextCall: .object(["tool": .string("app"), "input": .object(["action": .string("agent.read"),
                        "args": .object(["agent": .string("peer:" + peer.id)])])]))]) { _, new in new }
            return .object(fields)
        }
        do {
            let result = try await ProcessExecution().run(executable: node.path, arguments: [helper.path],
                currentDirectory: dataRoot, environment: ManagedProcess.agentEnvironment(environment), standardInput: bytes,
                timeoutSeconds: 166, outputByteLimit: nil, life: life)
            let receipt = result.stdout.data(using: .utf8).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
            guard result.exitCode == 0, let receipt else {
                return unconfirmed(result.timedOut ? "dot_helper_timeout" : result.exitCode != 0 ? "dot_helper_exit_failed"
                    : "dot_receipt_invalid", status: "outcome_unknown",
                    evidence: ["exit_code": .int(Int64(result.exitCode)), "timed_out": .bool(result.timedOut),
                        "stdout_tail": .string(String(result.stdout.suffix(2000))),
                        "stdout_tail_truncated": .bool(result.stdoutTruncated || result.stdout.count > 2000),
                        "stderr_tail": .string(String(result.stderr.suffix(1000))),
                        "stderr_tail_truncated": .bool(result.stderrTruncated || result.stderr.count > 1000),
                        "helper_receipt": receipt ?? .null])
            }
            return receipt
        } catch let stopped as ProcessRunCancellation {
            let result = stopped.result
            return unconfirmed("dot_helper_cancelled", status: "cancelled",
                evidence: ["process_error": .string(stopped.localizedDescription),
                    "exit_code": .int(Int64(result.exitCode)), "timed_out": .bool(result.timedOut),
                    "stdout_tail": .string(String(result.stdout.suffix(2000))),
                    "stdout_tail_truncated": .bool(result.stdoutTruncated || result.stdout.count > 2000),
                    "stderr_tail": .string(String(result.stderr.suffix(1000))),
                    "stderr_tail_truncated": .bool(result.stderrTruncated || result.stderr.count > 1000)])
        } catch {
            return unconfirmed(error is CancellationError ? "dot_helper_cancelled" : "dot_helper_process_failed",
                status: error is CancellationError ? "cancelled" : "outcome_unknown",
                evidence: ["process_error": .string(error.localizedDescription)])
        }
    }
}
