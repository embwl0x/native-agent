import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `QuietGoals.swift` | The goals no turn has touched in three weeks, shown to the night under a key bound to their text; the agent's own answer lets one stand, which counts as touching it, or ends it in the agent's own words, and one it does not answer stays as it is |

enum QuietGoals {
    private static let untouched: TimeInterval = 21 * 24 * 60 * 60
    private static let shownAtMost = 12

    struct Shown: Sendable {
        let key: String
        let id: String
        let fingerprint: String
        let line: String
    }

    struct Said: Sendable {
        let goal: String
        let holds: Bool
        let why: String

        init?(_ value: JSONValue) {
            guard let fields = value.objectValue, let goal = fields["goal"]?.nonblankString, let holds = fields["holds"]?.boolValue,
                  let why = fields["why"]?.nonblankString, why.count <= 300 else { return nil }
            (self.goal, self.holds, self.why) = (goal, holds, why)
        }
    }

    struct Answer: Codable, Sendable {
        let id: String
        let fingerprint: String
        let holds: Bool
        let why: String
    }

    static func shown(at now: Date, dataRoot: URL) async throws -> [Shown] {
        let goals = try await MemoryStore.resolvedStorage(dataRoot: dataRoot).listMemories(persona: nil, status: "active").filter { row in
            MemoryKindStamp.kind(of: row.metadata) == "goal" && row.isHeld(at: now)
        }
        let allowed = Set(DreamMemoryReading.eligible(goals.map(MindCore.MemoryRecord.init(stored:)), dataRoot: dataRoot).map(\.id))
        let quiet = goals.compactMap { row -> (row: StoredMemory, touched: Date)? in
            guard allowed.contains(row.id),
                  let touched = [row.createdAt, row.updatedAt, row.lastUsedAt].compactMap({ $0.flatMap(MemoryRecallScoring.parseTimestamp) }).max(),
                  now.timeIntervalSince(touched) >= untouched else { return nil }
            return (row, touched)
        }.sorted { ($0.touched, $0.row.id) < ($1.touched, $1.row.id) }
        return quiet.prefix(shownAtMost).enumerated().map { index, goal in
            let key = "g\(index + 1)", day = NativeTimestampFormat.plainZulu(goal.touched).prefix(10)
            return Shown(key: key, id: goal.row.id, fingerprint: MemoryManagerLane.contentFingerprint(goal.row.content),
                         line: DreamPart.redact("\(key) (last came up \(day)): \(goal.row.content.trimmingCharacters(in: .whitespacesAndNewlines))"))
        }
    }

    static func answers(_ said: [Said], to shown: [Shown]) -> [Answer] {
        let byKey = Dictionary(grouping: said, by: \.goal)
        return shown.compactMap { goal in
            guard let answers = byKey[goal.key], answers.count == 1, let answer = answers.first else { return nil }
            return Answer(id: goal.id, fingerprint: goal.fingerprint, holds: answer.holds, why: answer.why)
        }
    }

    static func settle(_ answer: Answer, night: String, dataRoot: URL) async throws {
        let memory = MemoryStore.resolvedOwner(dataRoot: dataRoot)
        guard !answer.holds else { return try await memory.recordRecallHits(ids: [answer.id]) }
        try await memory.endMemory(id: answer.id, fingerprint: answer.fingerprint, ending: .init(at: Date(), by: "dream:" + night, words: answer.why),
                                   context: MemoryWriteContext(turn: nil, senseReads: nil, telling: nil))
    }
}
