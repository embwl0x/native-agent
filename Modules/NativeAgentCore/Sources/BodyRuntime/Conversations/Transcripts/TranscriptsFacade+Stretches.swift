import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TranscriptsFacade+Stretches.swift` | The stretches of a conversation a window asks for away from its newest rows: found by row or by place in the whole of it as it stands, never cut inside a run of steps, those that meet made one, each with where it begins; only their rows are opened |

public struct TranscriptStretches: Sendable {
    public struct Part: Sendable {
        public var range: Range<Int>
        public var messages: [ChatMessage]
    }

    public var parts: [Part] = []
    public var newest: Int
    public var gap: TranscriptGap?
    public var gapIsAbove = false
}

extension TranscriptsFacade {
    @concurrent public nonisolated func stretches(_ ask: ConversationAsk, before newest: String?) async throws -> TranscriptStretches {
        guard let id = NativeAgentChatSessionID.normalizedPathComponent(ask.session) else { throw CocoaError(.fileReadInvalidFileName) }
        let lifeID = try DataRootLife.current(in: dataRoot)
        let (rows, stats, _) = try await checkedTranscript(id, cached: true)
        var wanted = Set(ask.away.flatMap { [$0.from, $0.through ?? $0.from] })
        if let newest { wanted.insert(newest) }
        if case .message(let message)? = ask.reaching { wanted.insert(message) }
        var places: [String: Int] = [:]
        for (place, row) in rows.enumerated() {
            if let id = row.savedMessageID, wanted.contains(id) { places[id] = place }
        }
        var found = TranscriptStretches(newest: newest.flatMap { places[$0] } ?? rows.count)
        func inRun(_ place: Int) -> Bool {
            let row = rows[place]
            return row.role == "tool" ? row.facts["kind"] != .string("interaction_mirror") : row.role == "system" && row.content.hasPrefix("[tool:")
        }
        let kept = Self.away(ask, places: places, of: rows.count, before: found.newest) { TranscriptGrouping.runs($0, of: rows.count, inRun) }
        let opened = try kept.flatMap { $0 }.inParallel { place -> ChatMessage? in
            let saved = try rows[place].extras
            return try? Self.shown(rows[place], from: saved, in: id)
        }
        var cards = TranscriptReadout(messages: opened.compactMap { $0 }), at = 0
        cards.interactions = InlineInteractionCoordinator.interactionsByRow(
            in: try kept.flatMap { $0 }.filter { rows[$0].isCard }.compactMap { try rows[$0].extras }, lifeID: lifeID)
        var unread = stats.rowsSinceUnread.map { rows.count - $0 }
        for range in kept {
            let read = opened[at..<(at + range.count)]
            at += range.count
            if let hole = read.lastIndex(where: { $0 == nil }) { unread = max(unread ?? 0, range.lowerBound + hole - read.startIndex) }
            found.parts.append(.init(range: range, messages: read.compactMap { $0 }))
        }
        if let unread {
            found.gapIsAbove = kept.first?.lowerBound == unread
            for (range, part) in zip(kept, found.parts) where range.lowerBound < unread && unread <= range.upperBound {
                let before = rows[range.lowerBound..<unread].reversed().lazy.compactMap(\.savedMessageID)
                found.gap = before.first { id in part.messages.contains { $0.id == id } }.map { TranscriptGap(after: $0) }
            }
        }
        let drawn = try await prepareTranscriptProjection(cards, sessionID: id).messages
        at = 0
        for index in found.parts.indices {
            let count = found.parts[index].messages.count
            found.parts[index].messages = Array(drawn[at..<(at + count)])
            at += count
        }
        return found
    }

    nonisolated static func away(_ ask: ConversationAsk, places: [String: Int], of count: Int, before newest: Int,
                                 whole: (Range<Int>) -> Range<Int> = { $0 }) -> [Range<Int>] {
        var ranges = ask.away.compactMap { stretch -> Range<Int>? in
            guard let from = places[stretch.from] ?? places[stretch.through ?? stretch.from],
                  let through = places[stretch.through ?? stretch.from] ?? places[stretch.from], from <= through else { return nil }
            return widened(from...through, before: stretch.before, after: stretch.after, of: count)
        }
        let reached: Int? = switch ask.reaching {
        case .message(let message)?: places[message]
        case .row(let row)?: count == 0 ? nil : min(max(0, row), count - 1)
        case nil: nil
        }
        if let reached { ranges.append(widened(reached...reached, before: pageRows, after: pageRows, of: count)) }
        return ranges.map { whole($0).clamped(to: 0..<newest) }
            .filter { !$0.isEmpty }.sorted { $0.lowerBound < $1.lowerBound }
            .reduce(into: [Range<Int>]()) { kept, next in
                if let last = kept.last, next.lowerBound <= last.upperBound {
                    kept[kept.count - 1] = last.lowerBound..<max(last.upperBound, next.upperBound)
                } else { kept.append(next) }
            }
    }

    private nonisolated static func widened(_ rows: ClosedRange<Int>, before: Int, after: Int, of count: Int) -> Range<Int> {
        let below = count - 1 - rows.upperBound
        return (rows.lowerBound - min(max(0, before), rows.lowerBound))..<(rows.upperBound + min(max(0, after), below) + 1)
    }
}
