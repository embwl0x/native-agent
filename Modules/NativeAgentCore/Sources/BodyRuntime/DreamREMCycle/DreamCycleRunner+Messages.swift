import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
import MindCore
// Blueprint: | `DreamCycleRunner+Messages.swift` | `DreamCycleRunner`, `gatherRecentMessagesAcrossSessions`: oldest-first whole exchanges, none an untrusted source steered (`ConversationHistory.unsteered`), so a dream is made only of what is the agent's own. |

extension DreamCycleRunner {
    private static let convCharBudget: Int = 160_000
    private static let convCountLimit: Int = 600


    static func mayHaveRecentMessages(since mark: Date, dataRoot: URL) -> Bool {
        let fm = FileManager.default
        let messagesDir = dataRoot.appendingPathComponent("chat", isDirectory: true)
            .appendingPathComponent("messages", isDirectory: true)
        let names: [String]
        do { names = try fm.contentsOfDirectory(atPath: messagesDir.path) }
        catch CocoaError.fileReadNoSuchFile { return false }
        catch { return true }
        let conversations: SessionConversation
        do { conversations = try SessionConversation(dataRoot: dataRoot, includingArchived: true) }
        catch { return true }
        for name in names where name.hasSuffix(".jsonl") {
            let url = messagesDir.appendingPathComponent(name)
            let mtime: Date
            do {
                let attrs = try fm.attributesOfItem(atPath: url.path)
                mtime = (attrs[.modificationDate] as? Date) ?? .distantPast
            } catch {
                return true
            }
            if mtime.addingTimeInterval(3600) <= mark { continue }
            let sid = (name as NSString).deletingPathExtension
            guard conversations.kind(sid)?.isOwnWork != true, !conversations.isHelper(sid) else { continue }
            return true
        }
        return false
    }

    func gatherRecentMessagesAcrossSessions(since mark: Date, through bound: Date? = nil) throws -> (
        messages: [(sessionId: String, role: String, content: String, source: String?)],
        newest: Date?,
        sources: [DreamSourceRef],
        material: [String: CognitiveReflectionCause],
        moreMessagesRemain: Bool,
        remaining: Int
    ) {
        let messagesDir = dataRoot.appendingPathComponent("chat", isDirectory: true)
            .appendingPathComponent("messages", isDirectory: true)
        let names: [String]
        do { names = try fm.contentsOfDirectory(atPath: messagesDir.path) }
        catch CocoaError.fileReadNoSuchFile { return ([], nil, [], [:], false, 0) }
        let conversations = try SessionConversation(dataRoot: dataRoot, includingArchived: true)
        struct Row {
            let at: Date;
            let sid: String;
            let mid: String?;
            let runID: String?;
            let role: String;
            let content: String;
            var lived = true
            let unsteered: Bool
        }
        var all: [Row] = []
        for name in names where name.hasSuffix(".jsonl") {
            let url = messagesDir.appendingPathComponent(name)
            let attrs = try fm.attributesOfItem(atPath: url.path)
            let mtime = (attrs[.modificationDate] as? Date) ?? .distantPast
            if mtime.addingTimeInterval(3600) <= mark { continue }
            let sid = (name as NSString).deletingPathExtension
            guard conversations.kind(sid)?.isOwnWork != true, !conversations.isHelper(sid) else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                let s = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
                if s.isEmpty { continue }
                let parsed = try JSONValue.parse(Data(s.utf8))
                guard case .object(let obj) = parsed else {
                    throw PersistenceCoreError.ioFailure("transcript row is not an object: \(url.path)")
                }
                var role = "unknown"
                var content = ""
                var messageId: String?
                if case .string(let r)? = obj["role"] { role = r.lowercased() }
                if case .string(let c)? = obj["content"] { content = c }
                if case .string(let mid)? = obj["id"] { messageId = mid }
                if !Self.identityRoles.contains(role.lowercased()) { continue }
                let metadata: [String: JSONValue]
                switch obj["metadata"] {
                case .object(let value)?: metadata = value
                case .string(let text)?:
                    guard case .object(let value) = try JSONValue.parse(Data(text.utf8)) else {
                        throw PersistenceCoreError.ioFailure("transcript metadata is not an object: \(url.path)")
                    }
                    metadata = value
                default: metadata = [:]
                }
                let runID = [obj["runId"], metadata["runId"]].lazy.compactMap { $0?.stringValue }.first { !$0.isEmpty }
                let lived = !CognitiveMechanicalRowKind.marksMechanicalRow(metadata)
                guard let at = NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(obj["createdAt"]?.stringValue) else {
                    throw PersistenceCoreError.ioFailure(
                        "Transcript occurrence time unavailable at \(url.path); preserve and repair its createdAt before dreaming it")
                }
                all.append(Row(at: at, sid: sid, mid: messageId, runID: runID, role: role, content: content, lived: lived,
                    unsteered: ConversationHistory.unsteered(metadata)))
            }
        }
        let paired = ConversationHistory.pairExchanges(all.map { ($0.sid, $0.runID, $0.role, $0.lived) })
        let ordered = paired.map { (exchange: $0.exchange, row: all[$0.row]) }.sorted { $0.row.at < $1.row.at }
        let exchangeByIndex = ordered.map(\.exchange)
        all = ordered.map(\.row)
        struct Exchange {
            let start: Int
            var rows: [(index: Int, row: Row)]
            var at: Date
            var length: Int
            let unsteered: Bool
        }
        func rowLength(_ row: Row) -> Int { row.role.count + row.content.count + 4 }
        var exchanges: [Exchange] = []
        let grouped = Dictionary(grouping: all.enumerated(), by: { exchangeByIndex[$0.offset] })
        for entries in grouped.values {
            let rows = entries.map { (index: $0.offset, row: $0.element) }
            guard let first = rows.first else { continue }
            exchanges.append(Exchange(start: first.index, rows: rows.filter { !$0.row.content.isEmpty }, at: rows.map { $0.row.at }.max() ?? first.row.at,
                length: rows.reduce(0) { $0 + ($1.row.content.isEmpty ? 0 : rowLength($1.row)) },
                unsteered: rows.allSatisfy(\.row.unsteered)))
        }
        exchanges.removeAll { exchange in
            exchange.at <= mark || bound.map { exchange.at > $0 } == true || !exchange.unsteered || exchange.rows.isEmpty
        }
        exchanges.sort { ($0.at, $0.start) < ($1.at, $1.start) }
        var pickedEntries: [(index: Int, row: Row)] = []
        var clippedIndex: Int?
        var used = 0, count = 0
        var moreMessagesRemain = false
        var newest: Date?, firstAt: Date?, stoppedAt: Date?
        for (index, exchange) in exchanges.enumerated() {
            if count + exchange.rows.count <= Self.convCountLimit, used + exchange.length <= Self.convCharBudget {
                pickedEntries.append(contentsOf: exchange.rows)
                used += exchange.length
                count += exchange.rows.count
                if firstAt == nil { firstAt = exchange.at }
                newest = exchange.at
                continue
            }
            if pickedEntries.isEmpty {
                for entry in exchange.rows.sorted(by: { $0.index > $1.index }) {
                    var length = rowLength(entry.row)
                    if pickedEntries.isEmpty, length > Self.convCharBudget {
                        clippedIndex = entry.index
                        length = Self.convCharBudget
                    }
                    guard count < Self.convCountLimit, used + length <= Self.convCharBudget else { break }
                    pickedEntries.append(entry)
                    used += length
                    count += 1
                }
                newest = exchange.at
                moreMessagesRemain = index + 1 < exchanges.count
            } else {
                stoppedAt = exchange.at
                moreMessagesRemain = true
            }
            break
        }
        if let last = newest, stoppedAt == last, let first = firstAt, first < last {
            newest = last.addingTimeInterval(-0.001)
        }
        pickedEntries.sort { $0.index < $1.index }
        var sources: [DreamSourceRef] = []
        var material: [String: CognitiveReflectionCause] = [:]
        let messages = pickedEntries.map { index, row -> (sessionId: String, role: String, content: String, source: String?) in
            let redacted = DreamPart.redact(row.content)
            let content = index == clippedIndex
                ? String(redacted.suffix(Self.convCharBudget - row.role.count - 4)) : redacted
            guard let mid = row.mid, !mid.isEmpty else { return (row.sid, row.role, content, nil) }
            let source = DreamSourceRef(
                kind: row.runID == nil ? "message" : "exchange",
                id: row.runID ?? mid, sessionID: row.sid,
                livedDate: DreamEntryProvenance.dateStem(for: row.at), messageID: row.runID == nil ? nil : mid)
            guard DreamPart.redact(source.reference) == source.reference else { return (row.sid, row.role, content, nil) }
            sources.append(source)
            material[source.reference] = CognitiveReflectionCause(text: "\(row.role):\n\(content)", sourcePeerIds: [])
            return (row.sid, row.role, content, source.reference)
        }
        let remaining = moreMessagesRemain
            ? newest.map { cutoff in exchanges.filter { $0.at > cutoff }.reduce(0) { $0 + $1.rows.count } } ?? 0 : 0
        return (messages, newest, sources, material, moreMessagesRemain, remaining)
    }

    private static let identityRoles: Set<String> = ["user", "assistant"]


}
