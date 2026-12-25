import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `NativeCognitionRuntime+RecallWeek.swift` | The last week of recall in counts, for `mind.why`: of the memories that came to mind and were judged, the share a reply stood on, and how many credited memories first arrived through a deliberate read; a reading, never a gate |

extension NativeCognitionRuntime {
    static func recallWeek(dataRoot: URL, now: Date = Date()) async -> RecallWeek {
        let since = now.addingTimeInterval(-7 * 86_400)
        let read: TurnTraceRecentReader.Snapshot
        do {
            read = try await TurnTraceRecentReader(dataRootOverride: dataRoot).read(
                now: now, since: since, kinds: ["mind.why"], includeFirstRetainedAt: false)
        } catch { return RecallWeek(unavailable: error.localizedDescription) }
        var judged: [String: (stoodOn: Int, unused: Int, late: Int?)] = [:]
        for event in read.events {
            guard let fields = event.payload.objectValue else { continue }
            if fields["lane"] == .string("interpretation"), let leaned = fields["leaned"]?.arrayValue, let unused = fields["unused"]?.arrayValue {
                let late: Int?
                if case .int(let count)? = fields["lateUse"] { late = Int(exactly: count) } else { late = nil }
                judged[event.turnId] = (leaned.count, unused.count, late)
            }
        }
        let stoodOn = judged.values.reduce(0) { $0 + $1.stoodOn }, came = judged.values.reduce(stoodOn) { $0 + $1.unused }
        let timed = judged.values.compactMap(\.late)
        return RecallWeek(since: since.formatted(.iso8601), turnsJudged: judged.count, cameToMind: came, replyStoodOn: stoodOn,
            shareStoodOn: came == 0 ? nil : (Double(stoodOn) / Double(came) * 1_000).rounded() / 1_000,
            lateUse: timed.isEmpty ? nil : timed.reduce(0, +), turnsWithTiming: timed.count, unreadableRows: read.unreadable)
    }
}

struct RecallWeek: Codable, Sendable {
    var unavailable: String?
    var since: String?
    var turnsJudged: Int?
    var cameToMind: Int?
    var replyStoodOn: Int?
    var shareStoodOn: Double?
    var lateUse: Int?
    var turnsWithTiming: Int?
    var unreadableRows: Int?
}
