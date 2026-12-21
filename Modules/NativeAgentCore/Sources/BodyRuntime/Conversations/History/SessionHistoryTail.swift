import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SessionHistoryTail.swift` | Locate the held whole-turn boundary before projecting messages. Compute half-budget checkpoints and final release only when the request needs a cut |

struct SessionTranscriptError: LocalizedError, Sendable {
    let errorDescription: String?
}

package struct SessionHistoryTail: Sendable {
    package struct Checkpoint: Sendable {
        package let row: Int
        package let characters: Int
        package let previousCharacters: Int
        package let threshold: Int
    }
    private let admission: SessionHistoryMessages.Admission
    private let starts: [Int]
    package var rowCount: Int { admission.renderables.count }

    package init(_ admission: SessionHistoryMessages.Admission) {
        self.admission = admission
        let shapes = admission.renderables.lazy.map { (role: $0.role, isTool: $0.isTool, run: $0.boundaryRunID) }
        var starts = Self.turnStarts(shapes)
        if admission.heldRows > 0 { starts.append(admission.heldRows) }
        self.starts = starts
    }

    static func turnStarts(_ rows: some Collection<(role: String, isTool: Bool, run: String?)>) -> [Int] {
        var runEnds: [String: Int] = [:]
        for (index, row) in rows.enumerated() {
            if let run = row.run, !run.isEmpty { runEnds[run] = index }
        }
        var starts: [Int] = []
        var heldThrough = -1
        for (index, row) in rows.enumerated() {
            if index > 0, index > heldThrough, row.role == "user", !row.isTool { starts.append(index) }
            if let run = row.run, let end = runEnds[run] { heldThrough = max(heldThrough, end) }
        }
        return starts
    }

    static func requireQuestion(_ id: String, in messages: [HistoryChatMessage]) throws {
        let matches = messages.filter { $0.extras?.objectValue?["id"] == .string(id) }
        guard !id.isEmpty, matches.count == 1, matches.first?.role == "user" else {
            throw ChatOrchestrationError.underlying("The resumed turn's saved question must identify exactly one user row; repair its transcript.")
        }
    }

    package static func select(_ messages: [HistoryChatMessage], beforeQuestionID: String? = nil,
                               excludingRunID: String? = nil) -> [HistoryChatMessage] {
        let end = beforeQuestionID.flatMap { id in messages.firstIndex { $0.extras?.objectValue?["id"] == .string(id) } } ?? messages.count
        return messages[..<end].filter {
            excludingRunID == nil || $0.extras?.objectValue?["runId"]?.stringValue != excludingRunID
        }
    }

    package func boundary(at identity: String?) -> Int? {
        guard let identity, let index = admission.renderables.firstIndex(where: { $0.historyIdentity == identity }) else { return nil }
        return index == 0 ? 0 : starts.first { $0 >= index }
    }

    private func checkpoints(halfBudgetCharacters: Int, after anchor: Int) -> [Checkpoint] {
        precondition(halfBudgetCharacters > 0)
        guard anchor < rowCount else { return [] }
        let prefixCharacters = SessionHistoryMessages.prefixCharacters(admission)
        let base = prefixCharacters[anchor]
        var checkpoints: [Checkpoint] = []
        var crossed = 0
        var previous = base
        for start in starts where start > anchor {
            let characters = prefixCharacters[start]
            let multiple = (characters - base) / halfBudgetCharacters
            if multiple > crossed {
                checkpoints.append(Checkpoint(row: start, characters: characters, previousCharacters: previous,
                    threshold: base + (crossed + 1) * halfBudgetCharacters))
                crossed = multiple
            } else if start == rowCount {
                checkpoints.append(Checkpoint(row: start, characters: characters, previousCharacters: previous, threshold: characters))
            }
            previous = characters
        }
        return checkpoints
    }

    package static func halfBudgetCharacters(windowTokens: Int, outputTokens: Int, charactersPerToken: Double) throws -> Int {
        guard charactersPerToken.isFinite, charactersPerToken > 0,
              let characters = Int(exactly: (Double(ContextBudgetPolicy.inputTokens(windowTokens: windowTokens, outputTokens: outputTokens))
                * charactersPerToken / 2).rounded(.down)) else {
            throw SessionTranscriptError(errorDescription: "The measured half-budget character count is not representable.")
        }
        return max(1, characters)
    }

    package func fittingCheckpoints(halfBudgetCharacters: Int, maximumRetainedCharacters: Double,
                                   after anchor: Int = 0) -> ArraySlice<Checkpoint> {
        let candidates = checkpoints(halfBudgetCharacters: halfBudgetCharacters, after: anchor)
        guard let total = candidates.last?.characters,
              let first = candidates.firstIndex(where: { Double(total - $0.characters) <= maximumRetainedCharacters }) else {
            return candidates.suffix(1)
        }
        return candidates[first...]
    }

    package func runs(from row: Int) -> Set<String> {
        Set(admission.renderables.dropFirst(row).lazy.compactMap { $0.replayed.isEmpty ? nil : $0.runId })
    }

    package func project(after checkpoint: Checkpoint) -> SessionHistoryMessages.Result {
        project(from: checkpoint.row)
    }

    package func project(from row: Int) -> SessionHistoryMessages.Result {
        SessionHistoryMessages.project(admission.renderables.dropFirst(row))
    }
}
