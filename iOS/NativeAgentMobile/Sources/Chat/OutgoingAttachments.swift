import Foundation
import NativeAgentShared
// Blueprint: | `OutgoingAttachments.swift` | The one protected file behind each attachment of a saved message or draft: written before the record, read back into it, and let go with the last record that names it |

enum OutgoingAttachments {
    struct Unreadable: LocalizedError, Sendable {
        let stop: OutgoingStop
        var errorDescription: String? { stop.line }
    }

    private static var directory: URL { URL.applicationSupportDirectory.appendingPathComponent("chat/outgoing", isDirectory: true) }

    private static func file(for attachment: MultimodalAttachment) throws -> URL {
        if attachment.isVoiceNote { return try MobileLocalStorage.recordingURL(id: attachment.id, mime: attachment.mime) }
        return directory.appendingPathComponent(SHA256Hex.of(Data(attachment.id.utf8)))
    }

    static func keep(_ attachments: [MultimodalAttachment]) throws {
        for attachment in attachments where !attachment.base64.isEmpty {
            let url = try file(for: attachment)
            if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > 0 { continue }
            if attachment.isVoiceNote {
                _ = try MobileLocalStorage.retainRecording(attachment)
                continue
            }
            guard let bytes = Data(base64Encoded: attachment.base64), bytes.base64EncodedString() == attachment.base64 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var folder = directory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            try bytes.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    static func owns(_ files: [MultimodalAttachment]) -> Bool {
        files.allSatisfy { file in
            guard let size = try? self.file(for: file).resourceValues(forKeys: [.fileSizeKey]).fileSize else { return false }
            return size > 0 && (file.byteSize == 0 || size == file.byteSize)
        }
    }

    static func data(_ attachment: MultimodalAttachment) throws -> Data {
        if !attachment.base64.isEmpty {
            guard let data = Data(base64Encoded: attachment.base64) else { throw CocoaError(.fileReadCorruptFile) }
            return data
        }
        let data = try Data(contentsOf: file(for: attachment))
        guard !data.isEmpty, attachment.byteSize == 0 || data.count == attachment.byteSize else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    @concurrent
    static func filled(_ send: OutgoingSend) async throws -> OutgoingSend {
        var filled = send
        do {
            for i in filled.attachments.indices where filled.attachments[i].base64.isEmpty {
                filled.attachments[i].base64 = try data(send.attachments[i]).base64EncodedString()
            }
        } catch CocoaError.fileReadNoSuchFile {
            throw Unreadable(stop: OutgoingStop(cause: .content,
                detail: "This \(PhoneDevice.name) can't read \(send.subject) any more. Remove this message and attach it again."))
        } catch {
            throw Unreadable(stop: OutgoingStop(cause: .phoneStorage,
                detail: "This \(PhoneDevice.name) can't open \(send.subject) yet. Tap Send to try again."))
        }
        let bytes = Dictionary(filled.attachments.map { ($0.id, $0.base64) }, uniquingKeysWith: { first, _ in first })
        filled.preparedMessage = send.preparedMessage.map { message in
            message.carrying(message.attachments?.map { attachment in
                var whole = attachment
                if whole.base64.isEmpty { whole.base64 = bytes[attachment.id] ?? "" }
                return whole
            })
        }
        guard filled.preparedMessage?.attachments?.contains(where: { $0.base64.isEmpty }) != true else {
            throw Unreadable(stop: OutgoingStop(cause: .content, detail: "I couldn’t match the saved files. Attach them again."))
        }
        return filled
    }

    @concurrent
    static func checked(_ attachments: [MultimodalAttachment]) async throws -> [MultimodalAttachment] {
        try attachments.map { attachment in
            guard attachment.isVoiceNote else { return attachment }
            guard attachment.byteSize > 0, attachment.byteSize <= ChatAttachmentTypeResolver.fileByteLimit,
                  let bytes = Data(base64Encoded: attachment.base64), bytes.count == attachment.byteSize else {
                throw NSError(domain: "VoiceNote", code: 3, userInfo: [NSLocalizedDescriptionKey:
                    "The voice recording is missing or exceeds the 10 MB limit. Record a shorter note."])
            }
            var reference = attachment
            reference.utterance?.audioReference = nil
            reference.path = nil
            return reference
        }
    }

    static func letGo(keeping attachments: [MultimodalAttachment]) {
        let kept = Set(attachments.compactMap { try? file(for: $0).lastPathComponent })
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where !kept.contains(name) {
            do { try FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
            catch { NSLog("[NativeAgentMobile] A sent attachment's file could not be removed: %@", error.localizedDescription) }
        }
    }
}

extension MultimodalAttachment {
    var isVoiceNote: Bool { type == "audio" && utterance != nil }

    var withoutBytes: MultimodalAttachment {
        var reference = self
        reference.base64 = ""
        return reference
    }
}
