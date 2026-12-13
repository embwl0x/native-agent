import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `TelegramPollLoop+Media.swift` | `TelegramPollLoop`: `chatAttachment`, `caption`, `unsupportedAttachmentKind` |

extension TelegramPollLoop {

    public static let defaultPhotoMaxBytes = ChatAttachmentTypeResolver.fileByteLimit

    static func chatAttachment(from message: TelegramMessage) -> TelegramMediaAttachment? {
        guard case .object(let extras)? = message.extras else { return nil }

        if case .array(let variants)? = extras["photo"], !variants.isEmpty {
            var best: [String: JSONValue]?
            var bestPixels = -1
            for variant in variants {
                guard case .object(let obj) = variant,
                      case .string(let fileId)? = obj["file_id"],
                      !fileId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { continue }
                let w = (obj["width"]?.integerValue.flatMap(Int.init(exactly:)) ?? obj["width"]?.stringValue.flatMap(Int.init)) ?? 0
                let h = (obj["height"]?.integerValue.flatMap(Int.init(exactly:)) ?? obj["height"]?.stringValue.flatMap(Int.init)) ?? 0
                guard w >= 0, h >= 0 else { continue }
                let (px, overflow) = w.multipliedReportingOverflow(by: h)
                guard !overflow else { continue }
                if px >= bestPixels {
                    bestPixels = px
                    best = obj
                }
            }
            if let best, case .string(let fileId)? = best["file_id"] {
                return TelegramMediaAttachment(
                    kind: "photo",
                    fileId: fileId,
                    mimeType: nil,
                    sizeBytes: (best["file_size"]?.integerValue.flatMap(Int.init(exactly:)) ?? best["file_size"]?.stringValue.flatMap(Int.init)),
                    bytes: nil,
                    captureFilename: nil
                )
            }
        }

        if case .object(let doc)? = extras["document"],
           case .string(let fileId)? = doc["file_id"],
           !fileId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let attachment = TelegramMediaAttachment(
                kind: "document",
                fileId: fileId,
                mimeType: doc["mime_type"]?.stringValue,
                sizeBytes: (doc["file_size"]?.integerValue.flatMap(Int.init(exactly:)) ?? doc["file_size"]?.stringValue.flatMap(Int.init)),
                bytes: nil,
                captureFilename: doc["file_name"]?.stringValue
            )
            if attachment.chatTypeAndMime != nil { return attachment }
        }

        return nil
    }

    static func caption(from message: TelegramMessage) -> String? {
        message.extras?.objectValue?["caption"]?.trimmedString
    }

    static func unsupportedAttachmentKind(from message: TelegramMessage) -> String? {
        guard case .object(let extras)? = message.extras else { return nil }
        if case .object(_)? = extras["video"] { return "video" }
        if case .object(_)? = extras["video_note"] { return "video" }
        if case .object(_)? = extras["document"], chatAttachment(from: message) == nil {
            return "document"
        }
        return nil
    }

    func notifyUnsupportedAttachment(kind: String, update: TelegramUpdate, message: TelegramMessage) async {
        await emitAttachmentDroppedTrace(
            kind: kind, reason: "unsupported_attachment_type", chatId: message.chatId, updateId: update.updateId,
            turn: nil
        )
        let notice = "I can't read that \(kind) in Telegram. Please send an image, PDF, TXT or MD file, or paste the relevant text."
        do {
            try await Self.defaultSendMessage(token, message.destination, notice)
            await recordReceipt(kind: "attachment_dropped", update: update, message: message,
                                text: "", reply: notice)
        } catch {
            await recordError(context: "send_unsupported_attachment_notice", error: String(describing: error),
                              update: update, message: message, text: nil)
        }
    }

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

    var chatAttachmentMaxBytes: Int {
        min(photoMaxBytes, ChatAttachmentTypeResolver.fileByteLimit)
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

    static func attachmentDroppedNotice(for error: Error) -> String {
        if let mediaError = error as? TelegramMediaDownloadError {
            switch mediaError {
            case .oversized(let reported, let cap):
                return "attachment_oversized: Attachment is \(reported) bytes; limit \(cap). Send a smaller file."
            case .missingFilePath:
                return "attachment_path_missing: Telegram returned no file path. Upload the file as a new attachment."
            case .httpError(let status):
                return "attachment_http_failed: Telegram download returned HTTP \(status). Check file access in Telegram before sending it again."
            case .malformedResponse:
                return "attachment_response_malformed: Telegram's download response was malformed. Paste the relevant text in this conversation."
            }
        }
        let redacted = TurnSecretRedactor.redactText(error.localizedDescription).trimmingCharacters(in: .whitespacesAndNewlines)
        return "attachment_download_failed: \(redacted). Check Telegram setup and file access before sending it again."
    }
}
