import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TelegramPollLoop+Saying.swift` | What a Telegram message says, brought whole: `saying` reads it with what the agent itself sent before it, `things` fetches and hears, `prepare` puts the words, the attachments and what could not be read together for the turn |

extension TelegramPollLoop {
    typealias PreparedSaying = (text: String, attachments: [TelegramMediaAttachment], saying: TelegramSaying)

    static let voiceByteLimit = 20 * 1024 * 1024

    func saying(_ message: TelegramMessage) async -> TelegramSaying {
        let ids = Set(message.all.compactMap { part -> Int? in
            guard let reply = part.replyTo, reply.fromUserId.map(String.init) == botIdentity,
                  reply.chatId == nil || reply.chatId == message.chatId else { return nil }
            return reply.messageId
        })
        var sent: [Int: TelegramSaying.Sent] = [:]
        if !ids.isEmpty {
            do { sent = try await TelegramUpdateInbox(offsetURL: offsetURL, dataRoot: dataRoot).sent(ids, chat: message.chatId) }
            catch { await recordError(context: "answered_message", error: String(describing: error), message: message) }
        }
        return TelegramSaying(message, bot: botIdentity, anyKind: Self.controlAuthorizationDecision(allowedChatIds: allowedChatIds,
            allowedUserIds: allowedUserIds, chatId: message.chatId, fromUserId: message.fromUserId) == .allowed, sent: sent)
    }

    func things() -> TelegramThings { TelegramThings { try await read($0) } }

    func prepare(_ received: TelegramSaying, things: TelegramThings, chatId: Int, updateId: Int, turn: Turn) async throws -> PreparedSaying {
        var saying = received
        var attachments: [TelegramMediaAttachment] = []
        for thing in saying.things {
            do {
                let reading = try await things.value(thing)
                attachments.append(reading.attachment)
                if thing.isSpoken, let spoken = reading.attachment.utterance?.text.trimmedNonEmpty { saying.heard(spoken) }
                if let unheard = reading.unheard { saying.couldNotRead(thing.name + ": " + unheard) }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                if error is CancellationError || Self.isSpeechPermissionDenial(error) { throw error }
                saying.couldNotRead(thing.name + ": " + Self.unread(error))
                await emitAttachmentDroppedTrace(kind: thing.media.kind, reason: String(describing: error),
                    chatId: chatId, updateId: updateId, turn: turn)
            }
        }
        return (saying.own ?? (attachments.isEmpty || saying.isOthers ? TelegramSaying.shared : ""), attachments, saying)
    }

    private func read(_ thing: TelegramSaying.Thing) async throws -> TelegramThings.Reading {
        let limit = thing.isSpoken ? Self.voiceByteLimit : ChatAttachmentTypeResolver.fileByteLimit
        let media = try await bring(thing, limit: limit)
        guard let bytes = media.bytes, !bytes.isEmpty else { throw TelegramMediaDownloadError.malformedResponse }
        var kept = media
        if media.kind == "photo" {
            guard let mime = Self.imageMime(forFilename: media.captureFilename, fallbackMime: media.mimeType) else {
                throw TelegramMediaDownloadError.malformedResponse
            }
            kept = TelegramMediaAttachment(kind: media.kind, fileId: media.fileId, mimeType: mime, sizeBytes: bytes.count,
                                           bytes: bytes, captureFilename: media.captureFilename)
        }
        guard ["voice", "audio", "video", "video_note"].contains(media.kind) else { return .init(attachment: kept) }
        guard hearsVoice else { return .init(attachment: kept, unheard: "hearing voice messages is off in this Mac's Telegram settings") }
        do {
            let heard = try await Self.hear(bytes)
            guard heard.text.trimmedNonEmpty != nil else { return .init(attachment: kept, unheard: "no words could be made out in it") }
            await voicePermissionNotice.setSent(false)
            kept.utterance = heard
            return .init(attachment: kept)
        } catch {
            if Task.isCancelled || error is CancellationError || thing.isSpoken && Self.isSpeechPermissionDenial(error) { throw error }
            return .init(attachment: kept, unheard: Self.unread(error))
        }
    }

    private func bring(_ thing: TelegramSaying.Thing, limit: Int) async throws -> TelegramMediaAttachment {
        guard let file = thing.kept else {
            return try await mediaDownloader.download(token: token, attachment: thing.media, maxBytes: limit)
        }
        guard let (bytes, mark) = try? KeptCopy.verified(file) else { throw TelegramMediaDownloadError.missingFilePath }
        let sentLimit = TelegramAssistantDeliveryDriver.largestFile
        guard bytes.count <= sentLimit else { throw TelegramMediaDownloadError.oversized(reportedBytes: bytes.count, capBytes: sentLimit) }
        if let digest = thing.digest, mark != digest { throw TelegramMediaDownloadError.missingFilePath }
        return TelegramMediaAttachment(kind: thing.media.kind, fileId: thing.media.fileId, sizeBytes: bytes.count, bytes: bytes,
                                       captureFilename: thing.media.captureFilename)
    }

    private static func hear(_ bytes: Data) async throws -> SpeechUtterance {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try bytes.write(to: file, options: .atomic)
        return try await SpeechListener.hear(fileAt: file)
    }

    private static func unread(_ error: any Error) -> String {
        switch error as? TelegramMediaDownloadError {
        case .oversized(let bytes, let cap)?: "it is \(bytes) bytes and the limit here is \(cap)"
        case .missingFilePath?: "the file is no longer there"
        case .httpError(let status)?: "Telegram answered HTTP \(status) when I fetched it"
        case .malformedResponse?: "Telegram sent something that is not the file"
        case nil: TurnSecretRedactor.redactText(error.localizedDescription).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    static func isSpeechPermissionDenial(_ error: any Error) -> Bool { error is SpeechListener.NotAllowed }
}
