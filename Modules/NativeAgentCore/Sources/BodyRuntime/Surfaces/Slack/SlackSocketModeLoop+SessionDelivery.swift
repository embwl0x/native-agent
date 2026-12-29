import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SlackSocketModeLoop+SessionDelivery.swift` | Journal previews; final recovery joins the preview writer before updating its message |

extension SlackSocketModeLoop {
    public func sessionDelivery(_ context: SessionTurnDelivery.Context) async throws -> SessionTurnDelivery.Recipient? {
        guard context.dataRoot.standardizedFileURL == dataRoot.standardizedFileURL else { return nil }
        guard let route = context.route, route.surface == "slack",
              let channel = route.destinationId, !channel.isEmpty,
              TransportAllowlist.SlackPolicy.allows(channelID: channel, userID: route.requesterUserId,
                  channels: config.ingressPolicy.allowedChannelIds, users: config.ingressPolicy.allowedUserIds) else {
            throw SlackInboundJournalError.malformed
        }
        let existing = try await deliveryJournal.answerRecord(runId: context.runID, originRunId: context.runID)
        let inbound: SlackInboundMessage
        if let existing {
            guard existing.assistantSessionId == context.sessionID,
                  existing.inbound.channelId == channel, existing.inbound.replyThreadTs == route.threadId,
                  existing.phase == .generating else { return nil }
            inbound = existing.inbound
        } else {
            inbound = .answer(context.runID, team: config.teamId ?? "", channel: channel,
                user: route.requesterUserId, thread: route.threadId)
        }
        try requireReplyAuthorization(for: inbound)
        guard await deliveryJournal.acquireHandler(eventId: inbound.eventId) else { return nil }
        do {
            if existing == nil {
                let record = try await deliveryJournal.reserveReply(inbound, reply: nil, runId: context.runID,
                    sessionId: context.sessionID, priorVerdict: nil)
                guard record.phase == .generating else {
                    await deliveryJournal.releaseHandler(eventId: inbound.eventId)
                    return nil
                }
            }
            let preview = replyPreview(for: inbound, sessionId: context.sessionID)
            return .init(progress: noticeSink(for: inbound, preview: preview), finish: { _ in
                await preview.finish()
                await deliveryJournal.releaseHandler(eventId: inbound.eventId)
                do {
                    if let response = try await TurnRunner.savedReply(dataRoot: dataRoot,
                        sessionId: context.sessionID, runId: context.runID) {
                        _ = try await recoverReply(response, originRunId: context.runID)
                    }
                } catch { await recordError(context: "session_reply", error: error, inbound: inbound) }
            })
        } catch {
            await deliveryJournal.releaseHandler(eventId: inbound.eventId)
            throw error
        }
    }
}
