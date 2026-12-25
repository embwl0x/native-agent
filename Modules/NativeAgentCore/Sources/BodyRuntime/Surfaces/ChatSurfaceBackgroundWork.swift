import Foundation
import NativeAgentCore
import MindCore
import ProviderRouting
import SenseCore
import PersistenceCore
import DeskCore
// Blueprint: | `ChatSurfaceBackgroundWork.swift` | `ChatSurfaceBackgroundWork`, `makeTelegramChatHandler`, `fileSystemPermissionNotice`; chat delivery |

public enum ChatSurfaceBackgroundWork {
    public static func makeTelegramChatHandler(
        dataRoot: URL,
        telegramSessions: TelegramSessionStore,
        client: TurnRunner,
        turnCompleted: @escaping @Sendable (String) -> Void
    ) -> TelegramProgressChatHandlerWithAttachments {
        let handler: TelegramProgressChatHandlerWithAttachments = { chatId, text, mediaAttachments, context in
            let destination = TelegramDestination(chatId: chatId, threadId: context.threadId)
            let sessionId: String
            if let pinnedSessionId = context.sessionId {
                sessionId = pinnedSessionId
            } else {
                sessionId = try await telegramSessions.activeSessionId(destination: destination)
            }
            let replyRoute = ChatToolSessionContext.ReplyRoute(
                surface: "telegram",
                destinationId: String(chatId),
                threadId: destination.threadId.map(String.init),
                requesterUserId: context.fromUserId.map(String.init)
            )
            let chatAttachments: [MultimodalAttachment] = mediaAttachments.compactMap { media in
                guard let bytes = media.bytes, !bytes.isEmpty else { return nil }
                let resolved = media.chatTypeAndMime
                return MultimodalAttachment(
                    type: resolved.type,
                    base64: bytes.base64EncodedString(),
                    mime: resolved.mime,
                    name: media.captureFilename,
                    byteSize: bytes.count,
                    utterance: media.utterance
                )
            }
            let request = TurnRequest(
                message: text,
                sessionID: sessionId,
                attachments: chatAttachments,
                persona: nil,
                surface: "telegram",
                suppressUserAppend: context.suppressUserAppend,
                verifiedSessionID: sessionId,
                verifiedChatID: String(chatId),
                verifiedUserID: context.fromUserId.map(String.init),
                replyRoute: replyRoute,
                attribution: context.turn.messageAttribution, pinnedRunID: context.runId
            )
            var turn = request.turn(dataRoot: context.turn.dataRoot, id: context.turn.id, parent: context.turn)
            turn.rows.inHand = await NativeAgentEngine.forRoot(dataRoot).told(context.inHand, in: sessionId)
            let admitted: TurnAdmission.Admitted<ChatResponse>
            do {
                defer { turnCompleted(sessionId) }
                admitted = try await TurnAdmission.shared.run(dataRoot: dataRoot, sessionID: sessionId,
                    arrival: request.arrival(context.suppressUserAppend ? .saved : .shown), turn: turn) { turn in
                    try await request.chat(on: client, holding: turn)
                }
            }
            switch admitted {
            case .ran(let response): return (response.output, TelegramPollLoop.replyFiles(response), nil)
            case .steered(let steered): return ("", [], steered.turnID)
            }
        }
        return handler
    }

    public static let systemPermissionsSpeechCardId = "system-permissions-speech"

    public static func fileSystemPermissionNotice(
        capability: String,
        dataRoot: URL,
        permissionStatus: @escaping @Sendable () -> SpeechPermissionSnapshot,
        assistanceCard: @escaping @Sendable (JSONValue) async throws -> AssistanceCardContent,
        notifications: any BackgroundWorkNotificationPort
    ) async {
        guard capability == "speechRecognition" else {
            nativeLog("SystemPermissionNotice: no remedy mapped for capability %@", capability)
            return
        }
        let liveStatus = permissionStatus()
        guard !liveStatus.isGranted else {
            await retireSystemPermissionCardIfGranted(dataRoot: dataRoot, permissionStatus: permissionStatus)
            return
        }
        do {
            let content = try await assistanceCard(.object([
                "kind": .string("speech"), "permission": .string(liveStatus.rawValue),
                "warningSummary": .string(liveStatus.warningSummary),
                "settingsLink": liveStatus.settingsLink.map(JSONValue.string) ?? .null
            ]))
            try await BodyNotice.tell(key: systemPermissionsSpeechCardId, from: "system_permissions",
                finding: liveStatus.rawValue, dataRoot: dataRoot) { id in
                guard !permissionStatus().isGranted else {
                    for matter in try await ForPerson.at(dataRoot).matters() where matter.face?.from == "system_permissions" {
                        try await BodyNotice.resolve(matter, dataRoot: dataRoot)
                    }
                    return
                }
                try await notifications.tell(Matter(id: id, form: .ask, from: "system_permissions",
                    title: content.title, summary: String(content.summary.prefix(500)), words: content.detail,
                    open: "page:trust/grant.speechRecognition",
                    choices: [.init(id: "view", label: "View"), .init(id: "archive", label: "Archive"),
                              .init(id: "dismiss", label: "Dismiss")]),
                    dataRoot: dataRoot, reach: .person(from: nil), turn: nil)
            }
        } catch {
            nativeLog("SystemPermissionNotice: permission matter could not be told: %@", error.localizedDescription)
        }
    }

    public static func retireSystemPermissionCardIfGranted(
        dataRoot: URL,
        permissionStatus: @escaping @Sendable () -> SpeechPermissionSnapshot
    ) async {
        guard permissionStatus().isGranted else { return }
        do {
            try await BodyNotice.resolve(key: systemPermissionsSpeechCardId, from: "system_permissions", dataRoot: dataRoot)
        } catch {
            nativeLog("SystemPermissionNotice: permission matter could not be resolved: %@", error.localizedDescription)
        }
    }

}

public struct SpeechPermissionSnapshot: Sendable {
    public let rawValue: String
    public let isGranted: Bool
    public let warningSummary: String
    public let settingsLink: String?

    public init(rawValue: String, isGranted: Bool, warningSummary: String, settingsLink: String?) {
        self.rawValue = rawValue
        self.isGranted = isGranted
        self.warningSummary = warningSummary
        self.settingsLink = settingsLink
    }
}
