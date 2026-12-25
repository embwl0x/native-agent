import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import DeskCore
// Blueprint: | `NativeAgentEngine+SessionDelivery.swift` | Bound-route reply delivery through canonical transcript and transport journals |

extension NativeAgentEngine {
    static func makeSessionDelivery(deviceSync: DeviceSync?, turns: TurnsFacade,
                                    transcripts: TranscriptsFacade) -> SessionTurnDelivery.Resolver? {
        guard let deviceSync else { return nil }
        return { [weak deviceSync, weak turns, weak transcripts] context, turn in
            guard let deviceSync, let turns, let transcripts else { return nil }
            let surface = ConversationSurfaceProfile(context.surface)
            if surface.isIOSRemote {
                guard deviceSync.dataRoot.standardizedFileURL == context.dataRoot.standardizedFileURL else { return nil }
                return try await deviceSync.bridge.sessionDelivery(context)
            }
            switch surface.id {
            case "telegram":
                guard let loop = await BackgroundLoopLifetimes.shared.loopRunner(loopId: "telegram_poll") as? TelegramPollLoop,
                      loop.dataRoot.standardizedFileURL == context.dataRoot.standardizedFileURL else { return nil }
                return try await loop.sessionDelivery(context, turn: turn)
            case "slack":
                guard let loop = await BackgroundLoopLifetimes.shared.loopRunner(loopId: "slack_socket_mode") as? SlackSocketModeLoop,
                      loop.dataRoot.standardizedFileURL == context.dataRoot.standardizedFileURL else { return nil }
                return try await loop.sessionDelivery(context)
            case "chat":
                let reply = await MacSessionReply(turns: turns, transcripts: transcripts, sessionID: context.sessionID, runID: context.runID,
                                                  turnID: turn.id)
                return .init(progress: { await reply.receive($0) }, finish: { _ in await reply.finish() })
            default: return nil
            }
        }
    }
}

@MainActor
private final class MacSessionReply {
    let turns: TurnsFacade
    let transcripts: TranscriptsFacade
    let sessionID: String
    let runID: String
    let turnID: String
    var bubble: String?
    var text = ""

    init(turns: TurnsFacade, transcripts: TranscriptsFacade, sessionID: String, runID: String, turnID: String) {
        self.turns = turns
        self.transcripts = transcripts
        self.sessionID = sessionID
        self.runID = runID
        self.turnID = turnID
    }

    func receive(_ event: TurnStreamEvent) {
        switch event {
        case .delta(let delta) where !delta.isEmpty:
            let bubble = openBubble()
            text += delta
            transcripts.updateMessageContent(id: bubble, in: sessionID, content: text)
        case .shown(let things) where bubble != nil || !things.isEmpty: transcripts.show(things, id: openBubble(), in: sessionID)
        default: break
        }
    }

    private func openBubble() -> String {
        if let bubble { return bubble }
        var metadata = ChatMessageMetadata()
        metadata.turnTraceId = turnID
        let row = ChatMessage(sessionId: sessionID, runId: runID, metadata: metadata)
        bubble = row.id
        transcripts.appendMessage(row, to: sessionID)
        turns.streamingSessions.insert(sessionID)
        turns.setStreamingBubbleID(row.id, for: sessionID)
        return row.id
    }

    func finish() async {
        func releasePresentation() {
            if let bubble, turns.streamingBubbleID(for: sessionID) == bubble {
                turns.streamingSessions.remove(sessionID)
                turns.setStreamingBubbleID(nil, for: sessionID)
            }
        }
        defer {
            releasePresentation()
            if let bubble { transcripts.settleLive(sessionID, only: bubble) }
        }
        do {
            _ = try await transcripts.refreshDisplayedMessages(sessionId: sessionID, cached: false)
            let rows = try await transcripts.savedMessages(in: sessionID) { $0.savedRunID == runID }
            let shown = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard rows.contains(where: { $0.role == "assistant"
                && (shown.isEmpty || $0.content.contains(shown)) }) else { return }
            releasePresentation()
            if let bubble { transcripts.removeMessage(id: bubble, from: sessionID) }
        } catch {
            nativeLog("Session reply is saved but its Mac view could not reload: %@", error.localizedDescription)
        }
    }
}
