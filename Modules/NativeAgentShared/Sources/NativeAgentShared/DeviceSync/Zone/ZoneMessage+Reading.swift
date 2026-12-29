import Foundation
// Blueprint: | `ZoneMessage+Reading.swift` | The saved row, the message as sent and the conversation inside a body, read field by field there while their own decoding stays exact: a row stands with words or an author, a message and a conversation with their name |

struct ZoneField: CodingKey, ExpressibleByStringLiteral {
    let stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
    init(stringLiteral value: String) { stringValue = value }
}

struct ZoneRow: Decodable {
    let row: ChatMessageRecord

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: ZoneField.self)
        let role = c.known("role", as: String.self), content = c.known("content", as: String.self)
        guard role != nil || content != nil else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "A row has words or an author."))
        }
        var row = ChatMessageRecord(id: c.known("id") ?? "", sessionId: c.known("sessionId"), role: role ?? "", content: content ?? "",
                                    createdAt: c.known("createdAt") ?? "", runId: c.known("runId"), source: c.known("source"),
                                    metadata: c.known("metadata"))
        row.retryQuestion = c.known("retryQuestion")
        row.textExtent = c.known("textExtent")
        row.interactionJSON = c.known("interactionJSON")
        row.interactionDescriptorJSON = c.known("interactionDescriptorJSON")
        row.interactionSessionID = c.known("interactionSessionID")
        row.cardFaceJSON = c.known("cardFaceJSON")
        row.viewFacesJSON = c.known("viewFacesJSON")
        row.face = c.known("face")
        self.row = row
    }
}

struct ZoneSent: Decodable {
    let message: BridgeMessage

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: ZoneField.self)
        message = BridgeMessage(
            id: try c.decode(String.self, forKey: "id"), sender: c.known("sender") ?? "", timestamp: c.known("timestamp") ?? .distantPast,
            text: c.known("text") ?? "", handed: c.known("handed"), sessionID: c.known("sessionID"), correlationID: c.known("correlationID"),
            metadata: c.known("metadata"), attachments: c.list("attachments", of: MultimodalAttachment.self)?.compactMap { $0 },
            signature: c.known("signature"))
    }
}

struct ZoneSession: Decodable {
    let session: ChatSession

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: ZoneField.self)
        let title = c.known("title", as: String.self) ?? ChatSession.placeholderTitle
        var session = ChatSession(id: try c.decode(String.self, forKey: "id"), title: title, createdAt: c.known("createdAt") ?? "")
        session.displayTitle = c.known("displayTitle") ?? title
        session.source = c.known("source")
        session.sourceKey = c.known("sourceKey")
        session.updatedAt = c.known("updatedAt")
        session.archived = c.known("archived")
        session.messageCount = c.known("messageCount")
        session.firstMessageAt = c.known("firstMessageAt")
        session.lastMessageAt = c.known("lastMessageAt")
        session.lastMessagePreview = c.known("lastMessagePreview")
        session.summary = c.known("summary")
        session.parentSessionId = c.known("parentSessionId")
        session.rootSessionId = c.known("rootSessionId")
        session.forkedAtMessageId = c.known("forkedAtMessageId")
        session.projectSpaceId = c.known("projectSpaceId")
        session.worktreePath = c.known("worktreePath")
        session.providerId = c.known("providerId")
        session.modelId = c.known("modelId")
        session.transcriptGeneration = c.known("transcriptGeneration")
        session.threadKind = c.known("threadKind")
        session.helperID = c.known("helperID")
        session.isWorkingConversation = c.known("isWorkingConversation")
        self.session = session
    }
}
