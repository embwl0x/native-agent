import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `PhoneRow+Bounds.swift` | A row fits its record: words too long for it, a row's or an ending's, are kept whole in a file named by the message and the words, which opens by a tap, and what still does not fit says its details are on the Mac |

extension PhoneRow {
    static func bounded(_ row: ChatMessageRecord, of name: String, in folder: URL) throws -> ChatMessageRecord {
        guard try !fits(row) else { return row }
        var row = row
        let (start, whole) = try kept(row.content, of: name, in: folder)
        if let whole {
            row.content = start
            row.textExtent = .excerpt
            if let words = row.face?.words { row.face?.words = Self.start(of: words) }
            var metadata = row.metadata ?? ChatMessageMetadata()
            metadata.attachments = (metadata.attachments ?? []) + [whole]
            row.metadata = metadata
        }
        guard try !fitPreviews(&row), try !fits(row) else { return row }
        var plain = ChatMessageRecord(id: row.id, sessionId: row.sessionId, role: row.role, content: row.content,
                                      createdAt: row.createdAt, runId: row.runId, source: row.source, metadata: nil)
        plain.textExtent = row.textExtent
        if let whole {
            plain.metadata = ChatMessageMetadata()
            plain.metadata?.attachments = [whole]
        }
        plain.face = TranscriptRowFace(seat: row.face?.seat ?? .left, line: "The details of this are on your Mac.")
        return plain
    }

    static func kept(_ words: String, of name: String, in folder: URL) throws -> (start: String, whole: PersistedAttachment?) {
        guard words.utf8.count > ZoneThing.excerptLimit else { return (words, nil) }
        let print = SHA256Hex.of(utf8: name + "\n" + words), data = Data(words.utf8)
        let file = folder.appendingPathComponent(print + ".txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        return (start(of: words), PersistedAttachment(id: "whole." + print.prefix(24), type: "file", mime: "text/plain",
                                                      name: ChatMessageRecord.wholeName, byteSize: Int64(data.count), path: file.path))
    }

    private static func start(of words: String) -> String {
        guard words.utf8.count > ZoneThing.excerptLimit else { return words }
        return ZoneThing.start(of: words) + ChatMessageRecord.TextExtent.excerpt.suffix
    }

    static func growing(_ row: ChatMessageRecord) throws -> ChatMessageRecord {
        var row = row
        if row.content.utf8.count > ZoneThing.contentLimit / 2 {
            row.content = ZoneThing.start(of: row.content, ZoneThing.contentLimit / 2) + "\n\nThe rest comes when I'm done."
        }
        if try !fitPreviews(&row), try !fits(row) { row.metadata = nil }
        return row
    }

    @discardableResult
    static func fitPreviews(_ row: inout ChatMessageRecord) throws -> Bool {
        if try fits(row) { return true }
        row.omitAttachmentPreviews()
        return false
    }

    private static func fits(_ row: ChatMessageRecord) throws -> Bool { try ZoneThing.text(row).utf8.count <= ZoneThing.contentLimit }
}
