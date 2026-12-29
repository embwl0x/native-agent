import Foundation
import NativeAgentCore
import SenseCore
import MindCore
import PersistenceCore
import ProviderRouting
import NativeAgentShared
// Blueprint: | `SlackSocketModeLoop+ReplyRecovery.swift` | Saved Slack response recovery, current authorization and retained delivery reconciliation. |

extension SlackSocketModeLoop {
    public func recoverReply(_ response: ChatResponse, originRunId: String,
                             route: AgentBridgeCompletionRoute? = nil, priorVerdict: String? = nil) async throws -> String {
        var indexed = try await deliveryJournal.answerRecord(runId: response.runId, originRunId: originRunId)
        if response.isSilentCompletion {
            if let indexed, let session = response.sessionId {
                guard try await settleSilentInbound(indexed.inbound, sessionId: session, runId: response.runId) else {
                    throw SlackInboundJournalError.malformed
                }
            }
            return "completed"
        }
        if indexed == nil, let route, let session = response.sessionId, let channel = route.destinationId, !channel.isEmpty {
            let inbound = SlackInboundMessage.answer(response.runId, team: config.teamId ?? "", channel: channel,
                user: route.requesterUserId, thread: route.threadId)
            try requireReplyAuthorization(for: inbound)
            indexed = try await deliveryJournal.reserveReply(inbound, reply: Self.preparedReply(response),
                runId: response.runId, sessionId: session, priorVerdict: priorVerdict)
        }
        guard let indexed else {
            throw SlackInboundJournalError.missingClaim(response.runId)
        }
        guard route == nil || indexed.inbound.channelId == route?.destinationId
            && indexed.inbound.replyThreadTs == route?.threadId else { throw SlackInboundJournalError.malformed }
        let eventId = indexed.inbound.eventId
        guard await deliveryJournal.acquireHandler(eventId: eventId) else { return "owed" }
        do {
            let verdict = try await recoverClaimedReply(response, eventId: eventId, priorVerdict: priorVerdict)
            await deliveryJournal.releaseHandler(eventId: eventId)
            return verdict
        } catch {
            await deliveryJournal.releaseHandler(eventId: eventId)
            throw error
        }
    }

    private func recoverClaimedReply(_ response: ChatResponse, eventId: String, priorVerdict: String?) async throws -> String {
        guard let record = try await deliveryJournal.record(eventId: eventId),
              let session = response.sessionId, record.assistantSessionId == session else {
            throw SlackInboundJournalError.missingClaim(response.runId)
        }
        let inbound = record.inbound
        if let phase = record.settledAssistantRuns?[response.runId] {
            guard ["delivered", "completed_without_post", "sent_unconfirmed", "failed_before_answer"].contains(phase) else {
                throw SlackInboundJournalError.malformed
            }
            let verdict = ["delivered", "completed_without_post"].contains(phase) ? "completed" : phase
            await settleRecordedDelivery(sessionId: session, runId: response.runId, verdict: verdict, inbound: inbound)
            return verdict
        }
        if record.assistantRunId == response.runId, record.phase.isTerminal, record.phase != .interrupted {
            let verdict = Self.replyVerdict(record)
            guard verdict != "owed" else { return verdict }
            await settleRecordedDelivery(sessionId: session, runId: response.runId, verdict: verdict, inbound: inbound)
            return verdict
        }
        try requireReplyAuthorization(for: inbound)
        if record.assistantRunId != response.runId {
            guard record.phase.isTerminal else { return "owed" }
            try await deliveryJournal.prepareSuccessor(eventId: record.inbound.eventId,
                response: Self.preparedReply(response),
                runId: response.runId, sessionId: session, priorVerdict: priorVerdict)
        } else if priorVerdict != nil || [.generating, .claimed, .interrupted].contains(record.phase) {
            _ = try await deliveryJournal.prepare(eventId: eventId, reply: Self.preparedReply(response), priorVerdict: priorVerdict)
        }
        guard await handleClaimedInbound(inbound) else { return "owed" }
        guard let settled = try await deliveryJournal.record(eventId: record.inbound.eventId),
              settled.assistantRunId == response.runId else {
            throw SlackInboundJournalError.missingClaim(response.runId)
        }
        let verdict = Self.replyVerdict(settled)
        if priorVerdict != nil {
            await settleRecordedDelivery(sessionId: session, runId: response.runId, verdict: verdict, inbound: inbound)
        }
        return verdict
    }

    static func replyVerdict(_ record: SlackInboundDeliveryRecord) -> String {
        switch record.phase {
        case .delivered, .completedWithoutPost: "completed"
        case .failedBeforeAnswer: "failed_before_answer"
        case .sentUnconfirmed: "sent_unconfirmed"
        default: "owed"
        }
    }

    static func preparedReply(_ response: ChatResponse) -> SlackPreparedReply {
        let ending: String?
        switch response.terminalState {
        case .stopped?: ending = "Stopped."
        case .failed?: ending = response.statusDetail ?? "Couldn't finish the reply."
        default: ending = nil
        }
        return preparedReply(output: response.output, ending: ending, attachments: response.attachments ?? [])
    }

    static func preparedReply(output: String, ending: String?, attachments: [MultimodalAttachment],
                              notice: String? = nil) -> SlackPreparedReply {
        let failedBeforeAnswer = ending != nil && output.isEmpty
        let text = (notice.map { $0 + "\n\n" } ?? "") + [output, ending].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        let wordless = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let uploads = uploadable(attachments).map {
            SlackPreparedUpload(path: $0.path ?? "", name: $0.name ?? URL(fileURLWithPath: $0.path ?? "").lastPathComponent,
                mime: $0.mime, wordsBefore: wordless ? nil : $0.wordsBefore)
        }
        return .make(text: wordless && !uploads.isEmpty ? uploads.map(\.name).joined(separator: ", ") : text,
                     uploads: uploads, failedBeforeAnswer: failedBeforeAnswer)
    }

    func settleRecordedDelivery(sessionId: String?, runId: String?, verdict: String, inbound: SlackInboundMessage) async {
        guard let sessionId, let runId else { return }
        do {
            try await TurnRunner.settleReplyCheckpoint(dataRoot: dataRoot, sessionId: sessionId,
                runId: runId, verdict: verdict, route: "slack")
        } catch {
            await recordError(context: "reply_checkpoint_settlement", error: error, inbound: inbound)
        }
    }

    public func reconcileSavedReplies() async throws {
        let records = try await deliveryJournal.unresolved()
        guard !records.isEmpty else { return }
        let policy = try TransportAllowlist.slackPolicy(dataRoot: dataRoot)
        for record in records {
            guard !Task.isCancelled else { throw CancellationError() }
            let inbound = record.inbound
            guard policy.permitsReply(to: inbound) else {
                await recordError(
                    context: "inbound_recovery_policy_mismatch",
                    error: SlackSocketModeError.api("Recovery paused: current Slack workspace or admission policy no longer matches the accepted message"),
                    inbound: inbound
                )
                continue
            }
            await spawnInboundHandling(inbound)
        }
    }

    func requireReplyAuthorization(for inbound: SlackInboundMessage) throws {
        let policy = try TransportAllowlist.slackPolicy(dataRoot: dataRoot)
        guard policy.permitsReply(to: inbound) else {
            throw SlackSocketModeError.api("Delivery paused: current Slack workspace or admission policy no longer matches the accepted message")
        }
    }
}
