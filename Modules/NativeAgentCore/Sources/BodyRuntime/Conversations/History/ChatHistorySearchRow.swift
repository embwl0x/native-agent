import Foundation
import GRDB
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ChatHistorySearchRow.swift` | Persisted transcript row indexed for history search, how it is read back from the history index with its receipt, and the words of a message a search reads |

struct ChatHistorySearchRow: Sendable {
    var valid: Bool
    var identity: String
    var role: String?
    var runId: String?
    var messageId: String?
    var timestamp: String?
    var rawContent: String?
    var content: String
    var searchable: String
    var instant: Date?
    var source: String?
    var author: String?
    var route: String?
    var peer: String?
    var tool: String?
    var displayPrefix: String
    var shape = 0
    var mechanical = false
    var attribution: MessageAttribution?
    var visible: String?
    var trace: String?
    var act: String?
    var whose: [String] = []
    var refs: [[String: JSONValue]] = []

    static func searched(_ content: String, in metadata: JSONValue?) -> String {
        if let fields = metadata?.objectValue, let body = FramedReply.read(content, metadata: fields) { return body.value }
        return ChatTranscriptBoilerplate.isBridgeRouted(rowMetadata: metadata) ? DelegatedReplyEnvelope(content).searchText : content
    }

    func basis(_ root: URL) -> TurnBasis {
        ConversationReader.basis(trace.map { ["turnTraceId": .string($0)] }, dataRoot: root)
    }

    var isToolRow: Bool { role?.lowercased() == "tool" }
    var isDamaged: Bool { !valid || shape != 2 }
}

extension ChatHistorySearchRow {
    init(_ line: Row, receipts: Bool, decoder: JSONDecoder) throws {
        let role: String? = line["role"], messageId: String? = line["message_id"], raw: String? = line["raw_content"]
        let content = (line["content"] as String?) ?? (role?.lowercased() == "tool" ? "" : raw ?? "")
        let attribution = try (line["attribution"] as Data?).map { try decoder.decode(MessageAttribution.self, from: $0) }
        self.init(valid: line["valid"], identity: (line["identity"] as String?) ?? messageId ?? "", role: role, runId: line["run_id"],
            messageId: messageId, timestamp: line["timestamp"], rawContent: raw, content: content,
            searchable: (line["searchable"] as String?) ?? content, instant: (line["instant"] as Double?).map(Date.init(timeIntervalSince1970:)),
            source: line["source"], author: line["author"], route: line["route"], peer: line["peer"], tool: line["tool"],
            displayPrefix: line["display_prefix"], shape: line["shape"], mechanical: line["mechanical"], attribution: attribution)
        trace = line["trace"]
        act = line["act"]
        if let data = line["whose"] as Data? { whose = try decoder.decode([String].self, from: data) }
        if let data = line["refs"] as Data? { refs = try decoder.decode([[String: JSONValue]].self, from: data) }
        guard isToolRow else { return }
        instant = (line["receipt_instant"] as Double?).map(Date.init(timeIntervalSince1970:))
        peer = line["receipt_peer"]
        guard receipts else { return }
        guard let packed = line["receipt_content"] as Data?,
              let receipt = String(data: try (packed as NSData).decompressed(using: .lzfse) as Data, encoding: .utf8)
        else { throw CocoaError(.fileReadCorruptFile) }
        self.content = receipt
        searchable = (line["receipt_searchable"] as String?) ?? receipt
    }
}
