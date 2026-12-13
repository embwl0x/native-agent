import Foundation
import NativeAgentCore
import SenseCore
import MindCore
import PersistenceCore
import ProviderRouting
import NativeAgentShared
// Blueprint: | `SlackSocketModeLoop+LiveNotices.swift` | Live Slack reply previews and deduplicated turn notices. |

private actor SlackTurnNoticeMemory {
    private var announced: Set<String> = []
    func claim(_ kind: String) -> Bool { announced.insert(kind).inserted }
    func release(_ kind: String) { announced.remove(kind) }
}

extension SlackSocketModeLoop {
    func replyPreview(for inbound: SlackInboundMessage, sessionId: String) -> SlackReplyPreview {
        SlackReplyPreview(publish: { text in
            guard !Task.isCancelled,
                  let record = try await deliveryJournal.record(eventId: inbound.eventId),
                  !record.phase.isTerminal, record.phase == .generating,
                  record.previewCreationUnknown != true,
                  let turn = ChatCancelFlag.inFlightTurns(dataRoot: dataRoot).first(where: {
                      $0.sessionId == sessionId && $0.runId == record.assistantRunId
                  }), !ChatCancelFlag.isRaised(turn.stop),
                  try CodexCompletionReadout.permitsDelivery(sessionId: sessionId, runId: record.assistantRunId,
                    configRoot: InstallPaths.current.bridgeConfigRoot(dataRoot: dataRoot), dataRoot: dataRoot)
            else { return }
            let redacted = TurnSecretRedactor.redactSlackPreview(text)
            guard let safe = SlackWebAPI.messageParts(redacted).first, !safe.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            var input: [String: JSONValue] = ["channel": .string(inbound.channelId), "text": .string(safe)]
            if let thread = inbound.replyThreadTs { input["thread_ts"] = .string(thread) }
            let authorize: @Sendable () throws -> Void = {
                try requireReplyAuthorization(for: inbound)
                guard !ChatCancelFlag.isRaised(turn.stop) else { throw CancellationError() }
            }
            let posted: JSONValue
            do {
                posted = try await SlackWebAPI.postMessage(input: input, dataRoot: dataRoot,
                    tokenOverride: config.botToken, updatingMessageTs: record.previewMessageTs, beforeDispatch: {
                        try authorize()
                        guard record.previewMessageTs == nil else { return }
                        try await deliveryJournal.recordPreview(eventId: inbound.eventId, messageTs: nil, creationUnknown: true)
                        do { try authorize() }
                        catch {
                            try await deliveryJournal.recordPreview(eventId: inbound.eventId, messageTs: nil, creationUnknown: false)
                            throw error
                        }
                    })
            } catch is CancellationError where ChatCancelFlag.isRaised(turn.stop) {
                return
            }
            guard Self.envelopeOK(posted) else {
                if record.previewMessageTs == nil, try SlackWebAPI.isProvenMessageRejection(posted) {
                    try await deliveryJournal.recordPreview(eventId: inbound.eventId, messageTs: nil, creationUnknown: false)
                }
                throw SlackSocketModeError.api("Live reply publication failed: \(posted)")
            }
            guard let ts = record.previewMessageTs ?? posted.objectValue?["response"]?.objectValue?["ts"]?.stringValue,
                  !ts.isEmpty else { throw SlackSocketModeError.api("Live reply acceptance has no message timestamp") }
            try await deliveryJournal.recordPreview(eventId: inbound.eventId, messageTs: ts, creationUnknown: false)
        }, failure: { error in
            await recordError(context: "reply_preview", error: error, inbound: inbound)
        })
    }

    func noticeSink(for inbound: SlackInboundMessage, preview: SlackReplyPreview) -> SlackChatProgressSink {
        let memory = SlackTurnNoticeMemory()
        let botToken = config.botToken
        let dataRoot = self.dataRoot
        let channelId = inbound.channelId
        let threadTs = inbound.replyThreadTs
        return { event in
            if case .delta(let chunk) = event { await preview.append(chunk); return }
            guard case .notice(let kind, let text) = event else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, await memory.claim(kind) else { return }
            var input: [String: JSONValue] = [
                "channel": .string(channelId),
                "text": .string(trimmed),
            ]
            if let threadTs { input["thread_ts"] = .string(threadTs) }
            do {
                let posted = try await SlackWebAPI.postMessage(input: input, dataRoot: dataRoot, tokenOverride: botToken, beforeDispatch: {
                    do { try requireReplyAuthorization(for: inbound) }
                    catch {
                        await memory.release(kind)
                        throw error
                    }
                })
                if try SlackWebAPI.isProvenMessageRejection(posted) { await memory.release(kind) }
                if !Self.envelopeOK(posted) {
                    await recordError(context: "turn_notice", error: SlackSocketModeError.api("Notice \(kind): \(posted)"), inbound: inbound)
                }
            } catch {
                await recordError(context: "turn_notice", error: error, inbound: inbound)
            }
        }
    }
}
