import Foundation
import NativeAgentShared
import MacNerves
import MindCore
import PersistenceCore
import NativeAgentCore
// Blueprint: | `SlackSocketModeLoop+Ingress.swift` | Configured Slack ingress shares persona selection, profiled chat and allowlist authority |

extension SlackSocketModeLoop {
    public static func offReason(dataRoot: URL) throws -> String {
        try SlackSocketModeConfig.socketModeSwitchedOff(dataRoot: dataRoot)
            ? "Socket Mode off" : "Slack not connected (no bot and app token)"
    }

    public static func ifConfigured(
        dataRoot: URL,
        chatClient makeChatClient: @escaping @Sendable () -> TurnRunner,
        turnCompleted: @escaping @Sendable (_ sessionID: String) -> Void,
        botEventIntake: @escaping SlackBotEventIntake
    ) throws -> SlackSocketModeLoop? {
        guard let cfg = try SlackSocketModeConfig.load(dataRoot: dataRoot), cfg.enabled else {
            return nil
        }
        let handler: SlackProgressChat = { inbound, attachmentNotice, sessionId, parent in
            let client = makeChatClient()
            let takeover = await MacWorkContinuation.admit(inbound.text)
            let prompt = """
            [from: slack, user: \(inbound.userId), channel: \(inbound.channelId)]
            \(inbound.words)
            """ + (attachmentNotice.map { "\n\n[Slack attachment preparation]\n" + $0 } ?? "")
            let replyRoute = ChatToolSessionContext.ReplyRoute(
                surface: "slack",
                destinationId: inbound.channelId,
                threadId: inbound.replyThreadTs,
                requesterUserId: inbound.userId
            )
            let envelope = TurnEnvelope(surface: "slack", verifiedChatId: inbound.channelId,
                verifiedUserId: inbound.userId, deliveryRoute: replyRoute)
            let request = TurnRequest(
                message: prompt,
                sessionID: sessionId,
                attachments: inbound.attachments,
                surface: "slack",
                envelope: envelope,
                verifiedSessionID: sessionId,
                verifiedChatID: inbound.channelId,
                verifiedUserID: inbound.userId,
                replyRoute: replyRoute,
                attribution: .direct(envelope, surface: "slack", team: inbound.teamId, name: inbound.userName),
                queryUserMessage: inbound.words
            )
            var turn = request.turn(dataRoot: parent.dataRoot, id: parent.id, parent: parent).with(\.macContinuation, takeover)
            turn.rows.inHand = await NativeAgentEngine.forRoot(dataRoot).told(inbound.inHand, in: sessionId)
            let admitted: TurnAdmission.Admitted<ChatResponse>
            do {
                defer { turnCompleted(sessionId) }
                admitted = try await TurnAdmission.shared.run(dataRoot: dataRoot, sessionID: sessionId, arrival: request.arrival(.shown),
                    turn: turn) { turn in
                    try await request.chat(on: client, holding: turn)
                }
            }
            switch admitted {
            case .ran(let response): return SlackSocketModeReply(text: response.output, attachments: response.attachments ?? [])
            case .steered(let steered): return SlackSocketModeReply(text: "", readBy: steered.turnID)
            }
        }
        return SlackSocketModeLoop(
            config: cfg,
            dataRoot: dataRoot,
            botEventIntake: botEventIntake,
            progressChatHandler: handler
        )
    }
}
