import Foundation
// Blueprint: | `HeldRow.swift` | `HeldRow`: one row of a conversation with everything drawn for it, its face and its resolved things, and a digest that is the same in every process for the same row |

public struct HeldRow: Codable, Sendable, Equatable, Identifiable {
    public var record: ChatMessageRecord
    public var things: [FaceResolvedAttachment]
    public var digest: String

    public var id: String { record.id }

    public init(live record: ChatMessageRecord, things: [FaceResolvedAttachment]) {
        (self.record, self.things, self.digest) = (record, things, "")
    }

    public init(_ record: ChatMessageRecord, things: [FaceResolvedAttachment]) throws {
        self.init(live: record, things: things)
        var told = self
        for index in told.things.indices { told.things[index].resource?.bookmark = Data() }
        digest = try StableHash.sortedJSONSHA256(told)
    }
}

extension HeldRow: TranscriptRow {
    public var role: String { record.role }
    public var content: String { record.content }
    public var createdAt: String { record.createdAt }
    public var runId: String? { record.runId }
    public var source: String? { record.source }
    public var metadata: ChatMessageMetadata? { record.metadata }
    public var standsAlone: Bool { record.face?.alone == true }
}

extension TranscriptPressInput where Row == HeldRow {
    public init(session: String, presentation: String, stretches: [HeldStretch], above: [TranscriptQuietLine] = [], live: HeldRow? = nil,
                openingParagraphs: Int, openingAt: String? = nil, pageRows: Int? = nil) {
        var shown = stretches.flatMap(\.rows)
        if let live {
            if let index = shown.lastIndex(where: { $0.id == live.id }) { shown[index] = live } else { shown.append(live) }
        }
        var door = TranscriptDoor(leading: above.flatMap(\.blocks), settingRows: true)
        door.apart = HeldStretch.joints(stretches)
        var cards: [String: [String]] = [:]
        for row in shown {
            guard let face = row.record.face else { continue }
            if let ids = face.cards { cards[row.id] = ids }
            if face.open != nil || face.answers != nil { door.said[row.id] = .init(open: face.open ?? [], answers: face.answers) }
            let after = (face.under ?? []).flatMap(\.blocks) + (face.trouble == nil ? [] : [TranscriptBlock(
                id: TranscriptBlockID.trouble, messageID: TranscriptBlockID.trouble, role: "system", kind: .attachment(.trouble),
                source: "", lead: .message, foldGroup: nil)])
            if !after.isEmpty { door.after[row.id] = after }
        }
        self.init(session: session, presentation: presentation, groups: TranscriptGrouping.groups(shown), cards: cards, faceEpoch: "",
                  face: { $0.record.face ?? .plain($0) }, door: door, liveID: live?.id, liveText: live?.content,
                  openingParagraphs: openingParagraphs, openingAt: openingAt, pageRows: pageRows)
    }
}
