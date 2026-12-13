import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SessionHistoryTail.swift` | Whole-turn checkpoints from the admitted replay and its row sizes: the held boundary, half-budget steps past it, then the residual released at once. |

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
    private let prefixCharacters: [Int]
    private let starts: [Int]
    package var rowCount: Int { admission.renderables.count }
    package var characters: Int { prefixCharacters[rowCount] }

    package init(_ admission: SessionHistoryMessages.Admission, rowCharacters: [String: Int]) {
        self.admission = admission
        var prefix = [0]
        for (index, entry) in admission.renderables.enumerated() {
            prefix.append(prefix[index] + (rowCharacters[entry.row.historyIdentity] ?? 0))
        }
        prefixCharacters = prefix
        var starts = Self.turnStarts(admission.renderables.map(\.row))
        if !admission.renderables.isEmpty { starts.append(admission.renderables.count) }
        self.starts = starts
    }

    static func turnStarts(_ rows: [SessionHistoryPromptRenderer.Renderable]) -> [Int] {
        var runEnds: [String: Int] = [:]
        for (index, row) in rows.enumerated() {
            if let run = row.runId, !run.isEmpty { runEnds[run] = index }
        }
        var starts: [Int] = []
        var heldThrough = -1
        for (index, row) in rows.enumerated() {
            if index > 0, index > heldThrough, row.role == "user", !row.isTool { starts.append(index) }
            if let run = row.runId, let end = runEnds[run] { heldThrough = max(heldThrough, end) }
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
        guard let identity, let index = admission.renderables.firstIndex(where: { $0.row.historyIdentity == identity }) else { return nil }
        return index == 0 ? 0 : starts.first { $0 >= index }
    }

    package func checkpoints(halfBudgetCharacters: Int, after anchor: Int = 0) -> [Checkpoint] {
        precondition(halfBudgetCharacters > 0)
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
        guard let first = candidates.firstIndex(where: { Double(characters - $0.characters) <= maximumRetainedCharacters }) else {
            return candidates.suffix(1)
        }
        return candidates[first...]
    }

    package func project(after checkpoint: Checkpoint) -> SessionHistoryMessages.Result {
        project(from: checkpoint.row)
    }

    package func project(from row: Int) -> SessionHistoryMessages.Result {
        SessionHistoryMessages.project(.init(renderables: Array(admission.renderables.dropFirst(row))))
    }
}
