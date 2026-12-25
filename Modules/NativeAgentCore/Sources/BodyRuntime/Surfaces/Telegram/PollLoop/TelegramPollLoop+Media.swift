import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `TelegramPollLoop+Media.swift` | What kind of picture a fetched Telegram photo is, and the trace of a thing that could not be brought |

extension TelegramPollLoop {
    static func imageMime(forFilename name: String?, fallbackMime: String?) -> String? {
        if let fallbackMime, fallbackMime.lowercased().hasPrefix("image/") {
            return fallbackMime.lowercased()
        }
        let suffix = (name.map { URL(fileURLWithPath: $0).pathExtension } ?? "").lowercased()
        switch suffix {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "bmp": return "image/bmp"
        case "heic": return "image/heic"
        default: return nil
        }
    }

    func emitAttachmentDroppedTrace(
        kind: String,
        reason: String,
        chatId: Int,
        updateId: Int,
        turn: Turn?
    ) async {
        let event = TurnTraceEvent(kind: "telegram.attachment_dropped",
            title: "telegram_attachment_dropped", status: "error", payload: .object([
                "attachmentKind": .string(kind),
                "reason": .string(TurnSecretRedactor.redactText(reason)),
                "chatId": .string(String(chatId)),
                "updateId": .int(Int64(updateId)),
                "surface": .string("telegram"),
            ]), createdAt: NativeTimestampFormat.fractionalZulu(Date()), turn: turn)
        await TurnTracePersistLane(dataRootOverride: dataRoot).append(event)
    }
}
