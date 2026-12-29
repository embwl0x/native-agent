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

    static func run(_ turn: AgentContactTurn, client: TurnRunner, dataRoot: URL,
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
        if acceptedMessage == nil, let send = turn.replyTo, turn.job == nil,
           turn.parts.allSatisfy({ if case .text = $0 { true } else { false } }),
           let peerID = try revalidated(principal, dataRoot: dataRoot).peerID {
            let from = "peer:" + peerID
            let claim = try await settle {
                try HeldSends(dataRoot: dataRoot).claim(send, contact: from, by: turn.taskID, text: plain, from: from,
                                                       attribution: turn.attribution)
            }
            if claim == .answered {
                return AgentContactOutcome(state: .completed, parts: [.text(HeldSends.answeredNote(send))])
            }
        }
        let runID = acceptedMessage?.runId ?? UUID().uuidString
        let enqueued: EnqueuedUserMessage
        if let acceptedMessage { enqueued = acceptedMessage } else {
            var request = try revalidated(principal, dataRoot: dataRoot).turnRequest(context: turn.context, plain: plain,
                attachments: attachments, messageID: turn.requestID, jobLines: jobLines, footer: turn.footer, attribution: turn.attribution)
            request.pinnedRunID = .some(runID)
            let pinnedSession = try TurnRunner.resolveSessionId(request.sessionID)
            try await turn.bindRun(pinnedSession, runID)
            enqueued = try await request.enqueue(on: client)
            await turn.inputCommitted()
        }
        let arriving = principal.turnRequest(context: turn.context, plain: plain, attachments: attachments,
            messageID: turn.requestID, jobLines: jobLines, footer: turn.footer, attribution: turn.attribution).consuming(enqueued)
        let admitted = try await TurnAdmission.admittedRun(turn: arriving.turn(dataRoot: dataRoot), arrival: arriving.arrival(.saved), dataRoot: dataRoot,
            waitForCapacity: true) { held in
            try Task.checkCancellation()
            if acceptedMessage != nil { try await turn.bindRun(session, enqueued.runId) }
            let current = try revalidated(principal, dataRoot: dataRoot)
            var request = current.turnRequest(context: turn.context, plain: plain,
                attachments: attachments, messageID: turn.requestID, originID: turn.bridgeInput?.originID,
                jobLines: jobLines, footer: turn.footer, attribution: turn.attribution)
            if let peerID = principal.peerID { AgentPeerStore(dataRoot: dataRoot).recordProof(peerID: peerID, inbound: true) }
            if let binding = turn.bridgeInput {
                request.message = plain
                request.contactFrame = nil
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
                    guard plain.hasPrefix(FramedReply.turnOpening), let header = plain.range(of: "]\n") else {
                        throw AgentContactFailure(code: -32603, message: "The saved builder header is unreadable; no turn ran.")
                    }
                    replyText = String(plain[header.upperBound...])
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
                    let detail = "The turn ended with this reply, but its delivery was not recorded: " + error.localizedDescription
                    nativeLog("Bridge task %@: %@", turn.taskID, detail)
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
                let outcome = try await streamOutcome(execution, heldTurn: heldTurn, session: session, runID: runID,
                                                      turn: turn, dataRoot: dataRoot, emit: emit)
                await MainActor.run {
                    ChatTurnCompleted.post(sessionID: session)
                }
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

    private static func streamOutcome(_ execution: ChatStreamExecution, heldTurn: Turn, session: String, runID: String,
                                      turn: AgentContactTurn, dataRoot: URL,
                                      emit: @Sendable (AgentContactProgress) async -> Void) async throws -> AgentContactOutcome {
        try await withTaskCancellationHandler {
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
                        if turn.principal.localHelperID != nil { await emit(.working) }
                    case .toolResult(_, _, let output):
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
                    case .notice, .toolUse, .replyTextSettled, .proseKept, .shown, .writing, .thinking, .unstartedStep: break
                    }
                }
            } catch {
                await execution.waitForProducerTermination()
                throw ProviderFailure.report(error, work: ranPartly ? .ranPartly : nil) ?? error
            }
            let settled = await execution.waitForProducerTermination()
            if let final, failure == nil, final.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               try TurnRunner.silentTurn(
                dataRoot: dataRoot, sessionId: session, runId: runID, turnId: heldTurn.id) != nil {
                return AgentContactOutcome(state: .completed, parts: [],
                    toolResult: .object(["status": .string("completed"), "silence": .string(heldTurn.id)]))
            }
            try Task.checkCancellation()
            guard let final, failure == nil else {
                let output = try final.map {
                    outputParts($0, attachments: try settled.get().attachments ?? [], taskID: turn.taskID, dataRoot: dataRoot, job: turn.job)
                }
                return AgentContactOutcome(state: waiting ? .inputRequired : .failed,
                    parts: output?.parts ?? [],
                    detail: waiting ? "Waiting for the user" : (failure ?? "The reply ended without a finished result") + ". Work: " + (
                        ranPartly ? "ran partly." : "outcome unknown."), replyRecovery: output?.recovery)
            }
            let response = try settled.get()
            let output = outputParts(final, attachments: response.attachments ?? [], taskID: turn.taskID,
                dataRoot: dataRoot, job: turn.job)
            let (state, detail) = AgentContactTaskState.settled(response)
            return AgentContactOutcome(state: state, parts: output.parts,
                detail: detail, replyRecovery: output.recovery)
        } onCancel: {
            let stop = Result { try ChatCancelFlag.request(on: heldTurn) }
            Task { try? await ChatCancelFlag.save(stop.get()) }
        }
    }

    static func reportParts(_ reply: String, taskID: String) -> [AgentContactPart] {
        var parts: [AgentContactPart] = reply.isEmpty ? [] : [.text(reply)]
        if let bytes = reply.data(using: .utf8), bytes.count <= 64000,
           let value = try? JSONDecoder().decode(JSONValue.self, from: bytes), case .object = value {
            parts.append(.data(value, metadata: .object(["source": .string("agent"), "taskId": .string(taskID)])))
        }
        return parts
    }

    static func outputParts(_ result: TurnEngineResult, attachments: [MultimodalAttachment], taskID: String, dataRoot: URL,
                            job: AgentContactJob?) -> (parts: [AgentContactPart], recovery: AgentContactReplyRecovery?) {
        let answer = ChatResponse.answerOnly(result.reply, workingCommentaryCharacters: result.workingCommentaryCharacters)
        let commentary = result.reply.prefix(max(0, result.workingCommentaryCharacters ?? 0))
        let report = reportParts(answer, taskID: taskID)
        let written = job == nil ? ChatWrittenFileArtifacts.files(from: result.toolDispatches, maximumBytes: AgentContactPart.maximumFileBytes) : []
        let (parts, failures) = AgentContactPart.carrying(report, attachments, after: commentary, taskID: taskID, here: false, written: written,
            jobFolder: job.map { _ in AgentContactJob.folder(taskID: taskID, dataRoot: dataRoot) })
        let recovery = failures.isEmpty ? nil : AgentContactReplyRecovery(source: AgentContactJob.folder(taskID: taskID, dataRoot: dataRoot).path,
            detail: failures.joined(separator: "; ") + ". Repair these artifacts, then read this retained task; do not repeat the work.")
        return (parts, recovery)
    }
}
