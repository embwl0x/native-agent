import MindCore
import Foundation
import NativeAgentShared
import ProviderRouting
import MacNerves
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `AgentContactRuntime.swift` | Contact worker execution, current authority and reply or repair settlement. |

enum AgentContactRuntime {
    private static func revalidated(_ principal: AgentBridgePrincipal, dataRoot: URL) throws -> AgentBridgePrincipal {
        if let id = principal.localHelperID {
            let bot = try BotDefinitionStore(dataRoot: dataRoot).get(id)
            guard bot.deleted != true else { throw AgentContactFailure.missing }
            return AgentBridgePrincipal(id: principal.id, peerID: principal.peerID, elevated: false,
                displayName: bot.name, localHelperID: id)
        }
        guard let peerID = principal.peerID else { return principal }
        guard let peer = try AgentPeerStore(dataRoot: dataRoot).list().first(where: { $0.id == peerID }),
              peer.grokSetup != "disconnected" else {
            throw AgentContactFailure(code: -32001, message: "The contact is no longer connected. Work: nothing ran.")
        }
        return AgentBridgePrincipal(id: principal.id, peerID: peerID,
            elevated: principal.elevated && peer.elevationAllowed, displayName: peer.name,
            replyOnly: principal.replyOnly)
    }

    static func run(_ turn: AgentContactTurn, client: SwiftNativeChatOrchestrationClient, dataRoot: URL,
                    enqueued acceptedMessage: EnqueuedUserMessage? = nil,
                    completionSender: (any AgentBridgeCompletionSending)? = nil,
                    emit: @escaping @Sendable (AgentContactProgress) async -> Void) async throws -> AgentContactOutcome {
        let principal = turn.principal
        let attachments = turn.parts.compactMap(\.attachment)
        let plain = turn.parts.compactMap { if case .text(let text) = $0 { return text }; return nil }.joined(separator: "\n")
        let acceptedMessage = acceptedMessage ?? turn.accepted
        let session = acceptedMessage?.sessionId ?? principal.storedConversation(turn.context)
        let jobLines: String
        if let job = turn.job {
            _ = try revalidated(principal, dataRoot: dataRoot)
            let inputs = try AgentContactJob.stage(turn.parts, taskID: turn.taskID, dataRoot: dataRoot)
            jobLines = AgentBridgeSurface.jobLines(folder: AgentContactJob.folder(taskID: turn.taskID, dataRoot: dataRoot), inputs: inputs, done: job.done)
        } else { jobLines = "" }
        // Only a message naming a held send by its reply_to answers it, and only the first does; any other message is an ordinary one. The claim
        // is the answer's one write, on the send's own record, by this task's id: a restart reads it there (AgentContactTasks.get).
        // The answer is words: a job or a message with files is ordinary work, and the send it names stays owed.
        if acceptedMessage == nil, let send = turn.replyTo, turn.job == nil,
           turn.parts.allSatisfy({ if case .text = $0 { true } else { false } }),
           let peerID = try revalidated(principal, dataRoot: dataRoot).peerID {
            let from = "peer:" + peerID
            let claim = await settle {
                Result { try HeldSends(dataRoot: dataRoot).claim(send, contact: from, by: turn.taskID, text: plain, from: from) }
            }
            if try claim.get() == .answered {
                return AgentContactOutcome(state: .completed, parts: [.text(HeldSends.answeredNote(send))])
            }
        }
        // Pin the minted run before enqueue so the canonical row keeps the same identity.
        let runID = acceptedMessage?.runId ?? UUID().uuidString
        let enqueued: EnqueuedUserMessage
        if let acceptedMessage { enqueued = acceptedMessage } else {
            var request = try revalidated(principal, dataRoot: dataRoot).turnRequest(context: turn.context, plain: plain,
                attachments: attachments, messageID: turn.requestID, jobLines: jobLines)
            request.pinnedRunID = .some(runID)
            let pinnedSession = try SwiftNativeChatOrchestrationClient.resolveSessionId(request.sessionID)
            try await turn.bindRun(pinnedSession, runID)
            enqueued = try await request.enqueue(on: client)
            await turn.inputCommitted()
        }
        // One turn at a time in this conversation: a second message waits for the first reply to finish instead of interleaving with it. Admission registers
        // the run for Stop before it waits.
        let arriving = principal.turnRequest(context: turn.context, plain: plain, attachments: attachments,
            messageID: turn.requestID, jobLines: jobLines).consuming(enqueued)
        let admitted = try await TurnAdmission.admittedRun(turn: arriving.turn(dataRoot: dataRoot), arrival: arriving.arrival(.saved), dataRoot: dataRoot,
            waitForCapacity: true) { held in
            try Task.checkCancellation()
            // Bind externally accepted messages only at admission.
            if acceptedMessage != nil { try await turn.bindRun(session, enqueued.runId) }
            // The wait suspends too; bind only current authority.
            let current = try revalidated(principal, dataRoot: dataRoot)
            var request = current.turnRequest(context: turn.context, plain: plain,
                attachments: attachments, messageID: turn.requestID, originID: turn.bridgeInput?.originID, jobLines: jobLines)
            if let peerID = principal.peerID { AgentPeerStore(dataRoot: dataRoot).recordProof(peerID: peerID, inbound: true) }
            if let binding = turn.bridgeInput {
                // The canonical queued row already carries its complete framed input. Preserve its selected session/persona without framing twice.
                request.message = plain
                request.sessionID = session
                request.verifiedSessionID = .some(session)
                request.ownedSessionID = binding.ownedSessionID
                request.persona = binding.persona
                guard let completionSender else {
                    throw AgentContactFailure(code: -32603, message: "Builder reply settlement is unavailable; no turn ran.")
                }
                let owner = try AgentContactIdentity(dataRoot: dataRoot).canonical("peer:" + current.id)
                let replyText: String
                if current.peerID != nil {
                    guard let words = AgentBridgeSurface.message(inTurn: plain) else {
                        throw AgentContactFailure(code: -32603, message: "The saved builder contact framing is unreadable; no turn ran.")
                    }
                    replyText = words
                } else {
                    let header = AgentBridgeSurface.turnHeader(peerName: principal.displayName, elevated: principal.elevated)
                    guard plain.hasPrefix(header) else {
                        throw AgentContactFailure(code: -32603, message: "The saved builder header is unreadable; no turn ran.")
                    }
                    replyText = String(plain.dropFirst(header.count))
                }
                request.queryUserMessage = .some(replyText)
                await emit(.working)
                let acceptedRequest = request.consuming(enqueued)
                let heldTurn = acceptedRequest.turn(dataRoot: dataRoot, id: held.id, parent: held)
                let reply = try await acceptedRequest.chat(on: client, holding: heldTurn)
                await MainActor.run {
                    ChatTurnCompleted.post(sessionID: session)
                }
                do {
                    try await ClaudeBridgeMessageRuntime.settleContactReply(turn: heldTurn, reply, request: request,
                        principal: current, owner: owner, replyID: binding.originID, answerID: turn.requestID, replyText: replyText,
                        session: session, client: client, sender: completionSender)
                    return ClaudeBridgeMessageRuntime.bridgeOutcome(reply, taskID: turn.taskID, result: [:])
                } catch {
                    // Settlement debt must not discard the produced answer or files.
                    let detail = "The recovered builder reply needs settlement repair: " + error.localizedDescription
                    RepairOwed.owe(dataRoot, id: turn.requestID, kind: .message, steeredBy: heldTurn.steeringStamp(),
                        operation: "bridge.reply.settle:" + turn.requestID, owner: turn.taskID,
                        words: detail, lever: "Repair this exact retained task and run; do not repeat the turn.")
                    return ClaudeBridgeMessageRuntime.bridgeOutcome(reply, taskID: turn.taskID,
                        result: ["detail": detail])
                }
            }
            let text = request.message
            let acceptedRequest = request.consuming(enqueued)
            let heldTurn = acceptedRequest.turn(dataRoot: dataRoot, id: held.id, parent: held)
            do {
                try Task.checkCancellation()
                await emit(.working)
                let execution = client.chatStreamExecution(message: text, sessionId: session, model: "", reasoningEffort: "",
                    fileAccess: request.fileAccess, attachments: attachments, persona: request.persona, surface: current.surface,
                    suppressUserAppend: true, turn: heldTurn)
                let outcome = try await withTaskCancellationHandler {
                    var final: TurnEngineResult?
                    var waiting = false
                    var failure: String?
                    var ranPartly = false
                    do {
                        for try await event in execution.events {
                            try Task.checkCancellation()
                            switch event {
                            case .delta(let delta):
                                ranPartly = ranPartly || !delta.isEmpty
                                await emit(.text(delta))
                            case .toolResult(_, let output):
                                ranPartly = ranPartly || !ChatToolOutcome.wasCancelled(output) || ChatToolOutcome.effectsUnknown(output)
                                if ChatToolOutcome.isWaitingOnPerson(output) {
                                    if case .object(let fields) = output,
                                       case .string(let id) = fields["approvalId"] ?? fields["approval_id"] {
                                        await emit(.approval(id))
                                    }
                                    waiting = true
                                    await emit(.waiting)
                                }
                            case .final(let result): final = result
                            case .error(let message): failure = message
                            case .notice, .toolUse, .replyTextSettled, .writing, .unstartedStep: break
                            }
                        }
                    } catch {
                        if Task.isCancelled { try? await MacChatTurnRuntime(dataRoot: dataRoot).stop(sessionId: session, runId: runID) }
                        await execution.waitForProducerTermination()
                        throw ProviderFailure.report(error, work: ranPartly ? .ranPartly : nil) ?? error
                    }
                    await execution.waitForProducerTermination()
                    if let final, failure == nil, final.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       try SwiftNativeChatOrchestrationClient.silentTurn(
                        dataRoot: dataRoot, sessionId: session, runId: runID, turnId: heldTurn.id) != nil {
                        return AgentContactOutcome(state: .completed, parts: [],
                            toolResult: .object(["status": .string("completed"), "silence": .string(heldTurn.id)]))
                    }
                    try Task.checkCancellation()
                    guard let final, failure == nil else {
                        let output = try final.map { try outputParts($0, taskID: turn.taskID, dataRoot: dataRoot, job: turn.job) }
                        return AgentContactOutcome(state: waiting ? .inputRequired : .failed,
                            parts: output?.parts ?? [],
                            detail: waiting ? "Waiting for the user" : (failure ?? "The reply ended without a finished result") + ". Work: " + (
                                ranPartly ? "ran partly." : "outcome unknown."), replyRecovery: output?.recovery)
                    }
                    let output = try outputParts(final, taskID: turn.taskID, dataRoot: dataRoot, job: turn.job)
                    let state: AgentContactTaskState = waiting ? .inputRequired : (final.completionState == .incomplete ? .failed : .completed)
                    return AgentContactOutcome(state: state, parts: output.parts,
                        detail: state == .failed ? "The work did not finish" : nil, replyRecovery: output.recovery)
                } onCancel: { Task { try? await MacChatTurnRuntime(dataRoot: dataRoot).stop(sessionId: session, runId: runID) } }
                await MainActor.run {
                    ChatTurnCompleted.post(sessionID: session)
                }
                // A started memory promotion finishes on its own; the reply and the session's next turn never wait for it.
                return outcome
            }
        }
        var outcome = switch admitted {
        case .ran(let value): value
        case .steered(let value): ClaudeBridgeMessageRuntime.steeredOutcome(value)
        }
        outcome.acceptedRunID = enqueued.runId
        return outcome
    }

    static func reportParts(_ reply: String, taskID: String) -> [AgentContactPart] {
        var parts: [AgentContactPart] = reply.isEmpty ? [] : [.text(reply)]
        if let bytes = reply.data(using: .utf8), bytes.count <= 64000,
           let value = try? JSONDecoder().decode(JSONValue.self, from: bytes), case .object = value {
            parts.append(.data(value, metadata: .object(["source": .string("agent"), "taskId": .string(taskID)])))
        }
        return parts
    }

    static func outputParts(_ result: TurnEngineResult, taskID: String, dataRoot: URL,
                            job: AgentContactJob? = nil) throws -> (parts: [AgentContactPart], recovery: AgentContactReplyRecovery?) {
        var parts = reportParts(result.reply, taskID: taskID)
        var failures: [String] = []
        if job != nil {
            let made = try AgentContactJob.fileParts(taskID: taskID, dataRoot: dataRoot, following: parts)
            parts = made.parts
            failures += made.failures
        } else {
            for attachment in ChatGeneratedImageArtifacts.attachments(from: result.toolDispatches, dataRoot: dataRoot) {
                do { parts.append(try AgentContactPart.output(attachment, taskID: taskID)) }
                catch { failures.append((attachment.path ?? attachment.name ?? "generated attachment") + ": " + error.localizedDescription) }
            }
            // Use successful write receipts as produced-file evidence; never infer paths from prose or arbitrary tool results.
            for file in ChatWrittenFileArtifacts.files(from: result.toolDispatches, maximumBytes: AgentContactPart.maximumFileBytes) {
                parts.append(.file(name: file.name, mediaType: file.mime, bytes: file.bytes,
                                   metadata: .object(["source": .string("agent"), "taskId": .string(taskID)])))
            }
        }
        let size = try JSONSerialization.data(withJSONObject: parts.map(\.wire03)).count
        guard size <= AgentContactPart.maximumOutputBytes else {
            throw AgentContactFailure(code: -32603,
                message: "Produced reply artifacts exceed the wire limit; reduce the named task's artifact sizes before retrieving them.")
        }
        let recovery = failures.isEmpty ? nil : AgentContactReplyRecovery(source: AgentContactJob.folder(taskID: taskID, dataRoot: dataRoot).path,
            detail: failures.joined(separator: "; ") + ". Repair these artifacts, then read this retained task; do not repeat the work.")
        return (parts, recovery)
    }
}
