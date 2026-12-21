import CryptoKit
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `SessionStrand.swift` | `SessionStrand`: the user's conversations as one lineage; another conversation gives only whole exchanges of one run, spoken and answered at the user's own door, and the mind stream gives the agent's own worded thoughts, woven in the order they settled; the lineage carries only the exchanges whose runs reach the model |

package struct SessionStrand: Sendable {
    package static let reach = 1_000_000

    package struct Member: Sendable {
        package let id: String
        let at: Date
        package let holdsMessages: Bool
    }

    package struct Lineage: Sendable {
        package let key: String
        package let conversations: [String]
        fileprivate let exchanges: [Set<String>]
        package fileprivate(set) var units: Set<String> = []

        package func carrying(_ runs: Set<String>) -> Lineage {
            var carried = self
            carried.units = exchanges.reduce(into: Set<String>()) { if !$1.isDisjoint(with: runs) { $0.formUnion($1) } }
            return carried
        }
    }

    package enum Taken: TurnPart { package static let unset: Set<String> = [] }

    struct Unreadable: Error {
        let conversation: String
        let cause: any Error
    }

    struct Unrecorded: LocalizedError {
        let errorDescription: String?
    }

    package let key: String
    let own: String
    package let members: [Member]
    private let owner: String?

    package static func user(_ sessionID: String, dataRoot: URL, turn: Turn) throws -> SessionStrand? {
        guard sessionID != Attention.stream, try MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: dataRoot),
              try TurnEngine.personContinuityAllowed(root: dataRoot, sessionID: sessionID, turn: turn) else { return nil }
        let index = try ChatSessionIndexFile.snapshot(at: dataRoot.appendingPathComponent("chat/sessions.json"))
        let sessions = index.sessionConversation
        let owner = TurnRunner.telegramOwnerId(dataRoot: dataRoot)
        func usersDoor(_ row: [String: JSONValue]) -> Bool {
            guard let id = row["id"]?.stringValue, sessions.kind(id)?.isPersonConversation == true, !sessions.isHelper(id) else { return false }
            switch row["source"]?.stringValue.map(ChatThreadKind.normalizedSource) {
            case "app"?, "ios"?: return true
            case "telegram"?: return owner.map { row["sourceKey"] == .string("telegram:" + $0) } == true
            default: return false
            }
        }
        guard index.rows.contains(where: { $0["id"]?.stringValue == sessionID && usersDoor($0) }) else { return nil }
        let members = index.rows.compactMap { row -> Member? in
            guard let id = row["id"]?.stringValue, id != sessionID,
                  NativeAgentChatSessionID.normalizedPathComponent(id) == id, row["archived"] != .bool(true),
                  id == Attention.stream || usersDoor(row) else { return nil }
            let last = row["lastMessageAt"]?.stringValue
            let at = last.flatMap(NativeTimestampFormat.parseISO8601FractionalFirst) ?? .distantFuture
            return Member(id: id, at: at, holdsMessages: (row["messageCount"]?.integerValue ?? 0) > 0 || last != nil)
        }.sorted { ($0.at, $0.id) > ($1.at, $1.id) }
        let root = SHA256.hash(data: Data(dataRoot.standardizedFileURL.path.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return SessionStrand(key: "user-strand-" + root, own: sessionID, members: members, owner: owner)
    }

    package static func holds(_ row: Experience, in units: Set<String>) -> Bool {
        !units.isEmpty && (units.contains(row.id) || row.cause.contains(where: units.contains)
            || row.evidence.contains { $0.source == "run" && units.contains($0.id) })
    }

    package func weave(own rows: [HistoryChatMessage], current: String?, before horizon: Date) -> Weave {
        Weave(strand: self, own: rows, current: current, horizon: horizon)
    }

    package struct Weave: Sendable {
        fileprivate let strand: SessionStrand
        fileprivate let horizon: Date
        fileprivate var units: [Unit]
        fileprivate var runs: Set<String>
        fileprivate var uncounted: [Range<Int>]
        fileprivate var counted = 0
        fileprivate var contributors: [String]
        fileprivate var taken: [Set<String>] = []

        fileprivate init(strand: SessionStrand, own rows: [HistoryChatMessage], current: String?, horizon: Date) {
            self.strand = strand
            self.horizon = horizon
            let own = SessionStrand.ownUnits(rows, in: strand.own)
            units = own
            runs = Set(rows.compactMap(SessionStrand.run) + [current].compactMap { $0 })
            uncounted = [own.indices]
            contributors = rows.isEmpty ? [] : [strand.own]
        }

        package mutating func reaches(_ member: Member) -> Bool {
            for i in uncounted.indices {
                while let index = uncounted[i].last, units[index].settled > member.at {
                    uncounted[i] = uncounted[i].lowerBound..<index
                    for row in units[index].rows {
                        guard let projected = SessionHistoryPromptRenderer.renderable(row) else { continue }
                        counted += projected.role == "user" ? projected.replayedUserText.count : projected.replayed.count
                        if counted >= SessionStrand.reach { return false }
                    }
                }
            }
            uncounted.removeAll(where: \.isEmpty)
            return counted < SessionStrand.reach
        }

        package mutating func take(_ rows: [HistoryChatMessage], from member: Member, unsteered thoughts: Set<String> = []) throws {
            var exchanges = try strand.exchanges(rows, in: member.id, before: horizon, excluding: runs, unsteered: thoughts)
            guard !exchanges.isEmpty else { return }
            if member.id != Attention.stream { contributors.append(member.id) }
            for exchange in exchanges {
                runs.formUnion(exchange.rows.compactMap(SessionStrand.run))
                taken.append(exchange.identities)
            }
            let start = units.count
            exchanges.sort { $0.settled < $1.settled }
            units += exchanges
            uncounted.append(start..<units.count)
        }

        package var woven: (rows: [HistoryChatMessage], lineage: Lineage) {
            let ordered = units.sorted { ($0.settled, $0.conversation, $0.index) < ($1.settled, $1.conversation, $1.index) }
            return (ordered.flatMap(\.rows), Lineage(key: strand.key, conversations: contributors, exchanges: taken))
        }
    }

    fileprivate struct Unit: Sendable {
        let conversation: String
        let index: Int
        let rows: [HistoryChatMessage]
        let settled: Date

        var identities: Set<String> {
            rows.reduce(into: []) { found, row in
                if let run = SessionStrand.run(row) {
                    found.insert(run)
                    found.insert(Experience.answer(run: run))
                }
                let metadata = row.extras?.objectValue?["metadata"]?.objectValue
                if row.role == "assistant", let turn = metadata?["turnTraceId"]?.stringValue { found.insert(turn) }
            }
        }
    }

    fileprivate static func run(_ row: HistoryChatMessage) -> String? {
        let shape = row.replayShape
        return shape.hasRun ? shape.runID : nil
    }

    private static func ownUnits(_ rows: [HistoryChatMessage], in conversation: String) -> [Unit] {
        let shapes = rows.map(SessionHistoryPromptRenderer.shape)
        let starts = Set(SessionHistoryTail.turnStarts(shapes))
        var units: [Unit] = [], start = 0, settled = Date.distantPast
        func close(_ end: Int) {
            guard end > start else { return }
            let slice = Array(rows[start..<end])
            if let at = rows[end - 1].recordedDate { settled = max(settled, at) }
            units.append(Unit(conversation: conversation, index: start, rows: slice, settled: settled))
            start = end
        }
        for index in rows.indices {
            if starts.contains(index) { close(index) }
            if shapes[index].role == "assistant", !shapes[index].isTool { close(index + 1) }
        }
        close(rows.count)
        return units
    }

    package static func thoughts(in rows: [HistoryChatMessage]) -> [String] {
        Set(rows.compactMap(run)).map(MindStream.thoughtID)
    }

    fileprivate func exchanges(_ rows: [HistoryChatMessage], in conversation: String, before horizon: Date,
                               excluding held: Set<String>, unsteered thoughts: Set<String>) throws -> [Unit] {
        var order: [String] = [], indices: [String: [Int]] = [:], first: [String: Int] = [:]
        let shapes = rows.map(\.replayShape)
        for (index, shape) in shapes.enumerated() {
            guard shape.hasRun, let run = shape.runID else { continue }
            if first[run] == nil { first[run] = index }
            guard !shape.isInlineCardPlaceholder else { continue }
            if indices[run] == nil { order.append(run) }
            indices[run, default: []].append(index)
        }
        var exchanges: [Unit] = []
        for run in order where !held.contains(run) {
            let all = indices[run] ?? []
            let roles = all.map { shapes[$0].role }
            guard roles.allSatisfy(["user", "assistant", "tool", "runtime"].contains), roles.filter({ $0 == "user" }).count <= 1,
                  let question = zip(all, roles).first(where: { $0.1 == "user" })?.0 ?? all.first,
                  conversation != Attention.stream || question == first[run] && thoughts.contains(MindStream.thoughtID(run)) else { continue }
            let exchange = all.drop(while: { $0 < question })
            let opened = conversation == Attention.stream ? Self.isOwnThought(rows[question]) : shapes[question].role != "user" || isOwners(rows[question])
            guard opened, let answer = exchange.last(where: { shapes[$0].role == "assistant" && !shapes[$0].isTool }),
                  conversation != Attention.stream || SessionHistoryPromptRenderer.renderable(rows[answer]) != nil,
                  exchange.allSatisfy({ Self.unsteered(rows[$0], role: shapes[$0].role) }) else { continue }
            guard let settled = rows[answer].recordedDate else {
                throw Unreadable(conversation: conversation,
                    cause: Unrecorded(errorDescription: "The answer of run \(run) has no readable recorded time."))
            }
            guard settled < horizon else { continue }
            let said = exchange.prefix(while: { $0 <= answer }).map { rows[$0] }
            exchanges.append(Unit(conversation: conversation, index: question, rows: said, settled: settled))
        }
        return exchanges
    }

    private static func unsteered(_ row: HistoryChatMessage, role: String) -> Bool {
        guard role == "user" || role == "assistant" else { return true }
        return ConversationHistory.unsteered(row.extras?.objectValue?["metadata"]?.objectValue)
    }

    private static func isOwnThought(_ row: HistoryChatMessage) -> Bool {
        let origin = row.extras?.objectValue?["metadata"]?.objectValue?["origin"]?.objectValue
        return SessionHistoryPromptRenderer.opensOwnThought(row) && origin?["peerSources"] == .array([])
            && origin?["elevatedPeerSources"] == .array([])
    }

    private func isOwners(_ row: HistoryChatMessage) -> Bool {
        let metadata = row.extras?.objectValue?["metadata"]?.objectValue
        guard SessionHistoryPromptRenderer.shape(row).role == "user",
              let binding = ConversationHistory.continuityBinding(role: "user", metadata: metadata)?.objectValue else { return false }
        if binding["participant"] == .string("local_operator") { return true }
        guard let owner else { return false }
        return binding["participant"] == .string("telegram:" + owner) && binding["scope"] == .string(owner + "\u{1F}")
    }
}
