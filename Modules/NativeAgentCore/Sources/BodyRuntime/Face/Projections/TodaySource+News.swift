import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TodaySource+News.swift` | News from `ForPerson`, finished requests apart from other changes, grouped by conversation. Each row counts the group and names only the newest matter it shows, by its conversation when that matter's own title is only the agent's name |

extension TodaySource {
    private static let newsHeld = 60

    struct Ended: Sendable, Equatable {
        let at: String
        let words: String

        init?(_ item: DeskItem) {
            guard item.status.isTerminal, let closed = item.closedAt else { return nil }
            at = closed
            words = item.pursuit?.closingWords ?? item.summary ?? item.status.displayLabel
        }
    }

    static func news(_ engine: NativeAgentEngine, titles: [String: String], pieces: [Piece], ended: [String: Ended]) async -> Self {
        var source = Self()
        source.ended = ended
        let leading = await source.pieceRows(pieces, engine: engine)
        let news: [Experience]
        do {
            news = try await visibleNews(engine.dataRoot).filter { note in
                guard note.face?.from == "desk" || note.face?.from == ForPerson.finishedPiece else { return true }
                return !pieces.contains { $0.represents(note) }
            }
        } catch {
            source.input["news"] = .object(["state": .string("unavailable"), "asked": held([], of: 0), "changed": held(leading, of: 0)])
            source.unavailable.append("I can't read what I have for you right now: " + error.localizedDescription)
            source.owed = true
            return source
        }
        let asked = news.filter { ForPerson.thread($0) != nil && $0.face?.row?.tone == .done }, answers = Set(asked.map(\.id))
        let agent = await engine.persona.displayName
        let named = { (title: String, session: String?) in title == agent ? session.flatMap { titles[$0] } ?? title : title }
        let done = await source.newsRows(asked, "asked", named: named, root: engine.dataRoot)
        let changed = await source.newsRows(news.filter { !answers.contains($0.id) }, "changed", named: named, root: engine.dataRoot, leading: leading)
        source.input["news"] = .object(["state": .string("available"), "asked": done, "changed": changed])
        return source
    }

    static func visibleNews(_ root: URL) async throws -> [Experience] {
        try await ForPerson.at(root).news().filter { matter in
            matter.face?.row != nil && !DeskNeedsUser.isOpen(matter) && !InboxItemRecord.isSystemLane(matter.face?.from ?? "")
        }
    }

    static func newsGroup(_ matter: Experience) -> String {
        (failed(matter) ? "failed:" : "") + (ForPerson.thread(matter)?.address ?? deskItem(matter).map { "desk:" + $0 } ?? matter.id)
    }

    private static func deskItem(_ matter: Experience) -> String? {
        matter.face?.from == "desk" ? matter.evidence.first { $0.source == "desk" }?.id : nil
    }

    private mutating func newsRows(_ notes: [Experience], _ kind: String, named: (String, String?) -> String, root: URL,
                                   leading: [JSONValue] = []) async -> JSONValue {
        let standing = Dictionary(grouping: notes, by: Self.newsGroup).values.compactMap { group -> (failed: Bool, key: String, newest: Experience, count: Int)? in
            guard let newest = group.first else { return nil }
            let key = "news:" + kind + ":" + newest.id
            return (Self.failed(newest), key, newest, group.count)
        }.sorted { left, right in
            left.failed != right.failed ? left.failed : (left.newest.at, left.key) > (right.newest.at, right.key)
        }
        var shown = leading
        for (broke, key, newest, count) in standing.prefix(Self.newsHeld) {
            guard let drawn = newest.face?.row else { continue }
            let thread = ForPerson.thread(newest)
            var session: String?
            if case .conversation(let id)? = thread { session = id }
            let open = thread == nil ? "card:" + newest.id : drawn.open ?? session.map { "chat:" + $0 }
            if let open, PartFace.isLink(open) { keys[key] = .object(["open": .string(open)]) }
            let over = drawn.tone == .done || broke ? nil : Self.deskItem(newest).flatMap { ended[$0] }.flatMap { $0.at > newest.at ? $0 : nil }
            let about = over?.words ?? TodayWords.once(drawn.detail ?? newest.face?.words ?? "", beside: drawn.title)
            let detail: String
            if newest.face?.from == ForPerson.answer, !broke {
                do {
                    detail = try await Self.closingWords(newest, root: root)
                    matters[key] = newest.id
                } catch {
                    unavailable.append("Reply \(newest.id): " + error.localizedDescription)
                    detail = open == nil ? "" : "Open the conversation to look for my reply."
                }
            } else {
                detail = kind == "asked" ? TodayWords.line(about) : TodayWords.firstSentence(about)
                matters[key] = newest.id
            }
            let at: JSONValue = NativeTimestampFormat.parseISO8601FractionalFirst(over?.at ?? drawn.at ?? newest.at).map { .double($0.timeIntervalSince1970) } ?? .null
            shown.append(.object(["key": .string(key), "source": .string(newest.face?.from ?? ""),
                "title": .string(TodayWords.withoutIDs(TodayWords.line(named(drawn.title, session), limit: 90))),
                "detail": .string(TodayWords.withoutIDs(detail)),
                "count": .int(Int64(count)), "failed": .bool(broke),
                "at": at]))
        }
        return Self.held(shown, of: standing.count)
    }

    private static func closingWords(_ matter: Experience, root: URL) async throws -> String {
        guard let ref = matter.evidence.first(where: { $0.source.hasPrefix(Matter.conversations) }),
              let session = NativeAgentChatSessionID.normalizedPathComponent(String(ref.source.dropFirst(Matter.conversations.count))) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let path = DataRootPaths.liveTranscript(session, in: root)
        let read = try await StandingTranscripts.now(session, at: path)
        guard let reply = read.value?.lines.last(where: { $0.savedID == ref.id })?.message,
              reply.role == "assistant", !reply.replayShape.isTool else { throw CocoaError(.fileReadNoSuchFile) }
        let words = reply.resultWords
        guard !words.isEmpty else { return "I left no closing words." }
        return TodayWords.line(words)
    }

    private static func failed(_ matter: Experience) -> Bool { matter.face?.row?.tone == .failed }

    private static func held(_ rows: [JSONValue], of standing: Int) -> JSONValue {
        .object(["rows": .array(rows), "more": .int(Int64(max(0, standing - newsHeld)))])
    }
}
