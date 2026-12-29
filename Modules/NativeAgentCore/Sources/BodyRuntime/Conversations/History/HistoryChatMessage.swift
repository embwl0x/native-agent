import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `HistoryChatMessage.swift` | One saved message as its readers hold it: its words and the facts it is chosen by, shared by every reading of its row, and the whole row read from its file when it is opened |

public struct HistoryChatMessage: Sendable, Codable {
    let row: SavedRow
    var foldedReply: LaidHistory.Speech.Utterance?
    private(set) var address: String?

    func addressed(_ label: String) -> Self {
        var copy = self
        copy.address = label
        return copy
    }

    func sameReading(as other: Self) -> Bool { mark == other.mark && address == other.address }

    private enum CodingKeys: String, CodingKey { case role, content, timestamp, extras }

    public var role: String { row.line.role }
    public var content: String { row.content }
    public var timestamp: String { row.line.timestamp ?? "" }
    public var extras: JSONValue? { get throws { row.bound(try row.saved(keeping: true)) } }

    var facts: [String: JSONValue] { row.line.metadata }
    var heading: [String: JSONValue] { ["metadata": .object(facts), "source": row.savedSource.map(JSONValue.string) ?? .null] }
    var session: String? { row.session }
    var directWords: String? { facts[DraftRevision.key] == nil ? content : nil }
    var isCard: Bool { facts["kind"] == .string(InlineInteractionWire.transcriptKind) }
    var recordedDate: Date? { row.line.date }
    var needsContactName: Bool { role == "user" && row.line.source != nil }
    var savedMessageID: String? { row.line.id.isEmpty ? nil : row.line.id }
    var savedRunID: String? { row.line.run }
    var mark: UInt64 { row.mark }
    var replayShape: SessionHistoryPromptRenderer.Shape { row.shape }

    func opened() throws -> [String: JSONValue] { try row.saved(keeping: true)?.objectValue ?? [:] }
    func passing() throws -> JSONValue? { row.bound(try row.saved(keeping: false)) }

    func says(_ words: String) -> Bool { row.hasWords && content == words }

    init(_ row: SavedRow) { self.row = row }

    public init(role: String, content: String, timestamp: String, extras: JSONValue?) {
        row = SavedRow(extras?.objectValue ?? [:], in: nil, from: .held(extras), role: role, content: content, timestamp: timestamp)
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(role: values.decode(String.self, forKey: .role), content: values.decode(String.self, forKey: .content),
                      timestamp: values.decode(String.self, forKey: .timestamp), extras: values.decodeIfPresent(JSONValue.self, forKey: .extras))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(role, forKey: .role)
        try values.encode(content, forKey: .content)
        try values.encode(timestamp, forKey: .timestamp)
        try values.encodeIfPresent(extras, forKey: .extras)
    }

    package func historyIdentity() -> String? {
        HistoryPlace(self)?.identity
    }
}
