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
                             route: AgentBridgeCompletionRoute? = nil) async throws -> String {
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
            let inbound = SlackInboundMessage(eventId: "answer:" + response.runId, teamId: config.teamId ?? "",
                channelId: channel, userId: route.requesterUserId ?? "", eventType: "answer", text: "",
                ts: "", threadTs: route.threadId, channelType: nil,
                isDirectMessage: channel.hasPrefix("D"), files: [], opensReplyThread: false)
            try requireReplyAuthorization(for: inbound)
            indexed = try await deliveryJournal.reserveReply(inbound,
                reply: Self.preparedReply(text: Self.replyText(response), attachments: response.attachments ?? []),
                runId: response.runId, sessionId: session)
        }
        guard let indexed else {
            throw SlackInboundJournalError.missingClaim(response.runId)
        }
        guard route == nil || indexed.inbound.channelId == route?.destinationId
            && indexed.inbound.replyThreadTs == route?.threadId else { throw SlackInboundJournalError.malformed }
        let eventId = indexed.inbound.eventId
        guard await deliveryJournal.acquireHandler(eventId: eventId) else { return "owed" }
        do {
            let verdict = try await recoverClaimedReply(response, eventId: eventId)
            await deliveryJournal.releaseHandler(eventId: eventId)
            return verdict
        } catch {
            await deliveryJournal.releaseHandler(eventId: eventId)
            throw error
        }
    }

    private func recoverClaimedReply(_ response: ChatResponse, eventId: String) async throws -> String {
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
            try await SwiftNativeChatOrchestrationClient.settleReplyCheckpoint(dataRoot: dataRoot, sessionId: session,
                                                                               runId: response.runId, verdict: verdict)
            return verdict
        }
        if record.assistantRunId == response.runId, record.phase.isTerminal, record.phase != .interrupted {
            let verdict = Self.replyVerdict(record)
            guard verdict != "owed" else { return verdict }
            try await settleCheckpoint(record, verdict: verdict)
            return verdict
        }
        try requireReplyAuthorization(for: inbound)
        if record.assistantRunId != response.runId {
            guard record.phase.isTerminal else { return "owed" }
            try await deliveryJournal.prepareSuccessor(eventId: record.inbound.eventId,
                response: Self.preparedReply(text: Self.replyText(response), attachments: response.attachments ?? []),
                runId: response.runId, sessionId: session)
        }
        if record.assistantRunId == response.runId,
           record.phase == .generating || record.phase == .claimed || record.phase == .interrupted {
            _ = try await deliveryJournal.prepare(
                eventId: record.inbound.eventId,
                reply: Self.preparedReply(text: Self.replyText(response), attachments: response.attachments ?? [])
            )
        }
        guard await handleClaimedInbound(inbound) else { return "owed" }
        guard let settled = try await deliveryJournal.record(eventId: record.inbound.eventId),
              settled.assistantRunId == response.runId else {
            throw SlackInboundJournalError.missingClaim(response.runId)
        }
        return Self.replyVerdict(settled)
    }

    private static func replyVerdict(_ record: SlackInboundDeliveryRecord) -> String {
        switch record.phase {
        case .delivered, .completedWithoutPost: "completed"
        case .failedBeforeAnswer: "failed_before_answer"
        case .sentUnconfirmed: "sent_unconfirmed"
        default: "owed"
        }
    }

    static func preparedReply(text: String, attachments: [MultimodalAttachment]) -> SlackPreparedReply {
        let uploads = uploadableImageAttachments(attachments).map {
            SlackPreparedUpload(path: $0.path ?? "", name: $0.name ?? URL(fileURLWithPath: $0.path ?? "").lastPathComponent, mime: $0.mime)
        }
        return .make(text: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !uploads.isEmpty
            ? "Generated image" : text, uploads: uploads)
    }

    /// A stopped or failed turn's saved words go out once, closed by the words this door already uses for a stop or a failure.
    static func replyText(_ response: ChatResponse) -> String {
        let ending: String
        switch response.terminalState {
        case .stopped?: ending = "Stopped."
        case .failed?: ending = response.statusDetail ?? "Couldn't finish the reply."
        default: return response.output
        }
        return [response.output, ending].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    func settleCheckpoint(_ record: SlackInboundDeliveryRecord, verdict: String) async throws {
        if let session = record.assistantSessionId, let run = record.assistantRunId {
            try await SwiftNativeChatOrchestrationClient.settleReplyCheckpoint(dataRoot: dataRoot, sessionId: session,
                                                                               runId: run, verdict: verdict)
        }
    }

    public func reconcileSavedReplies() async throws {
        let records = try await deliveryJournal.unresolved()
        guard !records.isEmpty else { return }
        let policy = try TransportAllowlist.slackPolicy(dataRoot: dataRoot)
        for record in records {
            guard !Task.isCancelled else { throw CancellationError() }
            let inbound = record.inbound
            // A credential/workspace change must not replay old workspace work into the newly selected Slack installation.
            guard Self.permitsReply(to: inbound, policy: policy) else {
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

    private static func permitsReply(to inbound: SlackInboundMessage, policy: TransportAllowlist.SlackPolicy) -> Bool {
        return (policy.teamId == nil || policy.teamId == inbound.teamId)
            && TransportAllowlist.SlackPolicy.allows(channelID: inbound.channelId, userID: inbound.userId,
                channels: policy.allowlist.chatIds, users: policy.allowlist.userIds)
    }

    func requireReplyAuthorization(for inbound: SlackInboundMessage) throws {
        guard Self.permitsReply(to: inbound, policy: try TransportAllowlist.slackPolicy(dataRoot: dataRoot)) else {
            throw SlackSocketModeError.api("Delivery paused: current Slack workspace or admission policy no longer matches the accepted message")
        }
    }
}
