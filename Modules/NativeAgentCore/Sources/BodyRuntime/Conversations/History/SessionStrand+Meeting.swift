import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `SessionStrand+Meeting.swift` | The opening and later words this turn has met, shared by its rounds and its posts. An unanswered user row is known by message, never credited as a whole exchange |

extension SessionStrand {
    struct Meeting: Sendable {
        var runs: Set<String> = []
        var rows: [HistoryChatMessage] = []
        var unanswered: [HistoryChatMessage] = []

        func lines(in root: URL) throws -> [String] {
            var groups: [String] = [], room: String?
            for row in rows + unanswered {
                guard let shown = try SessionHistoryPromptRenderer.renderable(row, dataRoot: root) else { continue }
                let line = shown.isTool ? shown.wire : "[" + shown.speaker + "] " + shown.wire
                if !groups.isEmpty, room == row.session { groups[groups.count - 1] += "\n" + line }
                else { groups.append(line) }
                room = row.session
            }
            return groups
        }
    }

    final class Met: NativeAgentCore.TurnPart, Sendable {
        static let unset: Met? = nil
        private struct Knowledge {
            var opening: Lineage?
            var runs: Set<String> = []
            var questions: [String: Set<String>] = [:]
        }
        private let state = Mutex(Knowledge())

        func opened(_ lineage: Lineage) {
            state.withLock { $0.opening = lineage }
        }

        func record(_ meeting: Meeting) {
            state.withLock { known in
                known.runs.formUnion(meeting.runs)
                for row in meeting.unanswered {
                    if let session = row.session, let id = row.savedMessageID {
                        known.questions[session, default: []].insert(id)
                    }
                }
            }
        }

        func posted(_ run: String) {
            state.withLock { _ = $0.runs.insert(run) }
        }

        func read(_ turn: Turn, in destination: String? = nil) async throws -> Meeting {
            let known = state.withLock { $0 }
            guard let session = turn.session, let opening = known.opening else { return Meeting() }
            let root = turn.dataRoot, reader = SessionHistoryReader(dataRoot: root)
            let asking = turn[ChatTurnSteering.Speech.self]?.session
            let destination = destination ?? (turn.looksFresh ? asking : nil)
            if turn.looksFresh && destination == nil { return Meeting() }
            var result = Meeting()
            if destination == nil || destination == session, session != Attention.stream, let seen = opening.saw[session],
               seen.stamp != SnapshotTailOpLog.fileStamp(DataRootPaths.liveTranscript(session, in: root)) {
                let local = try await SessionStrand.transcript(session, reader: reader)
                if let standing = local.value {
                    if destination == session, let missing = standing.replay.missing { throw missing }
                    for line in standing.lines.reversed() {
                        if !seen.lacks(place: line.start) { break }
                        guard let row = line.message, row.role == "assistant", !row.replayShape.isTool, !row.isCard,
                              !row.row.line.isWorkCopy, let run = SessionStrand.run(row), run != turn.run,
                              !opening.runs.contains(run), !known.runs.contains(run) else { continue }
                        result.runs.insert(run)
                        result.rows.append(opening.here.map { row.addressed($0) } ?? row)
                    }
                    result.rows.reverse()
                }
            }
            if destination == session { return result }
            guard !opening.localOnly, let strand = try SessionStrand.view(from: session, dataRoot: root, turn: turn) else { return result }
            var lineage = opening
            for (id, questions) in known.questions {
                lineage.saw[id, default: Seen(stamp: .absent)].opening.formUnion(questions)
            }
            let other = try await strand.settled(since: lineage, besides: known.runs.union(result.runs),
                                                reader: reader, in: destination, asking: asking)
            result.runs.formUnion(other.runs)
            result.rows += other.rows
            result.unanswered = other.unanswered
            return result
        }
    }

    func unanswered(in standing: StandingTranscript, since seen: Seen?, besides known: Set<String>,
                    among company: inout Company) -> [HistoryChatMessage] {
        var asking: [HistoryChatMessage] = []
        for line in standing.lines.reversed() {
            if let seen, !seen.lacks(place: line.start) { break }
            guard let row = line.message, row.role == "user", !row.isCard, !row.row.line.isWorkCopy,
                  row.savedMessageID != nil, seen?.presented(row) != true, let run = Self.run(row), !known.contains(run) else { continue }
            let others = MomentProvenance([row]).others(than: owner)
            if others.isSubset(of: company.trusted(among: others)) { asking.append(row) }
        }
        return asking.reversed()
    }
}
